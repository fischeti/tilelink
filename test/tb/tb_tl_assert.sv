// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `tl_assert`.
//   * Legal traffic, including dropping valid and changing an unaccepted beat: no violation.
//   * Misaligned Get, size above `MaxSize`, control change mid-burst, source reuse, response without
//     request: each must be flagged.
//   * An atomic and an Intent are legal on the link, and flagged on the same link without them. A
//     4-byte atomic is flagged on a link whose atomics are at most 2 bytes, a 2-byte one is not.
//   * The config constructors fill in `SizeWidth`, `MaxSize`, `Atomics`, `AtomicSize` and `Hints`;
//     `tl_cfg_valid` rejects bad configs; `tl_cfg_fits` takes a link that sends no more than the
//     port takes.
// The bus is reset between phases.
`include "tilelink/typedef.svh"

(* astli_test *)
module tb_tl_assert;
  import tl_pkg::*;
  // Bursts up to 16 bytes, below the 128 a 3-bit size could encode.
  localparam tl_cfg_t Cfg = tl_uh_cfg(.data_width(4), .mst_width(2), .max_size(4));
  `TL_TYPEDEF_ALL(tl, Cfg)

  logic clk, rst_n, force_stall;
  // 10 ns clock; a run that hangs fails after 10000 cycles.
  chl_tb_clk_rst #(
    .ResetCycles(4),
    .MaxCycles  (10000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no()
  );

  logic    use_direct;
  tl_req_t req, req_bfm, req_direct;
  tl_rsp_t rsp, rsp_slave, rsp_direct;
  assign req = use_direct ? req_direct : req_bfm;
  assign rsp = use_direct ? rsp_direct : rsp_slave;

  tl_burst_slave #(
    .Cfg(Cfg)
  ) i_dut (
    .clk_i  (clk),
    .rst_ni (rst_n),
    .stall_i(force_stall),
    .req_i  (req_bfm),
    .rsp_o  (rsp_slave)
  );

  tl_bfm #(
    .Cfg(Cfg)
  ) i_bfm (
    .clk_i(clk),
    .req_o(req_bfm),
    .rsp_i(rsp_slave)
  );

  // Instantiated directly: Verilator resolves `bind` parameters in the wrong scope.
  // Fatal(0) so the test can count violations.
  tl_assert #(
    .Cfg  (Cfg),
    .Fatal(1'b0)
  ) i_tl_assert (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(req),
    .tl_rsp_i(rsp)
  );

  // The same bus, checked as a link without atomics and hints.
  tl_assert #(
    .Cfg  (tl_hint_term_cfg(tl_atomics_cfg(Cfg))),
    .Fatal(1'b0)
  ) i_tl_assert_plain (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(req),
    .tl_rsp_i(rsp)
  );

  // The same bus, checked as a link whose atomics are at most 2 bytes.
  tl_assert #(
    .Cfg  (tl_uh_cfg(.data_width(4), .mst_width(2), .max_size(4), .atomic_size(1))),
    .Fatal(1'b0)
  ) i_tl_assert_small (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(req),
    .tl_rsp_i(rsp)
  );

  function automatic logic [Cfg.DataWidth-1:0] mk_mask(logic [2:0] size, logic [31:0] addr);
    logic [Cfg.DataWidth-1:0] m;
    int unsigned n, off;
    n   = 1 << size;
    off = addr % Cfg.DataWidth;
    m   = '0;
    for (int unsigned b = 0; b < Cfg.DataWidth; b++) if ((b >= off) && (b < off + n)) m[b] = 1'b1;
    return m;
  endfunction

  function automatic tl_chan_a_t mk_get(logic [31:0] addr, logic [2:0] size, logic [1:0] src);
    tl_chan_a_t a = '0;
    a.opcode  = Get;
    a.size    = size;
    a.source  = src;
    a.address = addr;
    a.mask    = mk_mask(size, addr);
    return a;
  endfunction

  function automatic tl_chan_a_t mk_put(logic [31:0] addr, logic [2:0] size, logic [1:0] src);
    tl_chan_a_t a = '0;
    a.opcode  = PutFullData;
    a.size    = size;
    a.source  = src;
    a.address = addr;
    a.mask    = mk_mask(size, addr);
    a.data    = 32'hDEAD_BEEF;
    return a;
  endfunction

  // The slave takes one request at a time, so these run one after another.
  task automatic do_get(input logic [31:0] addr, input logic [2:0] size, input logic [1:0] source);
    i_bfm.send_msg(mk_get(addr, size, source));
  endtask

  task automatic do_put(input logic [31:0] addr, input logic [2:0] size, input logic [1:0] source);
    i_bfm.send_msg(mk_put(addr, size, source));
  endtask

  // Violations seen up to the last `fired()` call.
  int unsigned n_seen;

  // Did the checker fire since the last call?
  function automatic bit fired();
    automatic bit f = (i_tl_assert.n_violations > n_seen);
    n_seen = i_tl_assert.n_violations;
    return f;
  endfunction

  // Idle the bus and reset, so the checker starts clean.
  task automatic phase_reset();
    use_direct  = 1'b0;
    req_direct  = '0;
    rsp_direct  = '0;
    force_stall = 1'b0;
    i_bfm.reset();
    rst_n = 1'b0;
    repeat (3) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);
    void'(fired()); // ignore anything from the reset itself
  endtask

  initial begin
    automatic int unsigned n_plain, n_small;
    phase_reset();

    // ---- legal: drop valid and change a beat while stalled, then normal traffic ----
    force_stall = 1'b1;
    @(posedge clk);
    i_bfm.present_then_abort(mk_get(32'h0000_0040, 3'd2, 2'd1));
    i_bfm.present_change_present(mk_get(32'h0000_0010, 3'd0, 2'd1),
                                 mk_put(32'h0000_0014, 3'd2, 2'd2));
    force_stall = 1'b0;
    @(posedge clk);

    do_get(32'h0000_0040, 3'd2, 2'd1); // aligned word Get
    do_put(32'h0000_0044, 3'd2, 2'd2); // aligned word PutFullData
    do_get(32'h0000_0011, 3'd0, 2'd3); // single-byte Get, lane 1

    do_put(32'h0000_0080, 3'd3, 2'd1); // 8-byte Put   -> 2-beat A burst -> AccessAck
    do_get(32'h0000_0080, 3'd3, 2'd2); // 8-byte Get   -> 2-beat AccessAckData burst
    do_put(32'h0000_0100, 3'd4, 2'd1); // 16-byte Put  -> 4-beat A burst
    do_get(32'h0000_0100, 3'd4, 2'd3); // 16-byte Get  -> 4-beat AccessAckData burst
    repeat (8) @(posedge clk); // wait for the last response
    assert (!fired())
      else $error("legal traffic: single beats, bursts, stalled valid-drop -> silent");

    // ---- misaligned Get ----
    phase_reset();
    do_get(32'h0000_0042, 3'd2, 2'd1);
    repeat (4) @(posedge clk);
    assert (fired()) else $error("misaligned Get (addr 0x42, size 2) -> a_addr_aligned fires");

    // ---- size above MaxSize, offered but never accepted ----
    phase_reset();
    @(negedge clk);
    use_direct         = 1'b1;
    req_direct.a       = mk_get(32'h0000_0200, 3'd5, 2'd1);
    req_direct.a_valid = 1'b1;
    @(negedge clk);
    assert (fired()) else $error("32-byte Get on a 16-byte MaxSize link -> a_size_max fires");

    // ---- atomic and Intent, offered but never accepted ----
    phase_reset();
    @(negedge clk);
    use_direct          = 1'b1;
    req_direct.a        = mk_get(32'h0000_0200, 3'd2, 2'd1);
    req_direct.a.opcode = ArithmeticData;
    req_direct.a_valid  = 1'b1;
    n_plain             = i_tl_assert_plain.n_violations;
    n_small             = i_tl_assert_small.n_violations;
    @(negedge clk);
    assert (!fired() && (i_tl_assert_plain.n_violations > n_plain))
      else $error("atomic -> legal with Atomics, a_opcode_legal_c fires without");
    assert (i_tl_assert_small.n_violations > n_small)
      else $error("4-byte atomic on a link with 2-byte atomics -> a_atomic_size fires");
    req_direct.a        = mk_get(32'h0000_0202, 3'd1, 2'd1);
    req_direct.a.opcode = ArithmeticData;
    n_small             = i_tl_assert_small.n_violations;
    @(negedge clk);
    assert (!fired() && (i_tl_assert_small.n_violations == n_small))
      else $error("2-byte atomic -> legal with 2-byte atomics");
    req_direct.a.opcode = Intent;
    n_plain             = i_tl_assert_plain.n_violations;
    @(negedge clk);
    assert (!fired() && (i_tl_assert_plain.n_violations > n_plain))
      else $error("Intent -> legal with Hints, a_opcode_legal_c fires without");
    req_direct.a.opcode = Get;
    n_plain             = i_tl_assert_plain.n_violations;
    @(negedge clk);
    assert (!fired() && (i_tl_assert_plain.n_violations == n_plain))
      else $error("Get -> legal with and without atomics and hints");

    // ---- control change mid-burst ----
    phase_reset();
    i_bfm.send_msg_bad_const(mk_put(32'h0000_0100, 3'd4, 2'd1));
    repeat (4) @(posedge clk);
    assert (fired()) else $error("A control changed mid-burst -> a_burst_const fires");

    // ---- source reused in the cycle its response arrives ----
    phase_reset();
    @(negedge clk); // drive away from the sampling edge
    use_direct         = 1'b1;
    req_direct         = '0;
    rsp_direct         = '0;
    req_direct.d_ready = 1'b1;

    req_direct.a       = mk_get(32'h0000_0200, 3'd2, 2'd1);
    req_direct.a_valid = 1'b1;
    rsp_direct.a_ready = 1'b1;
    @(negedge clk);

    req_direct.a        = mk_get(32'h0000_0204, 3'd2, 2'd1);
    req_direct.a_valid  = 1'b1;
    rsp_direct.a_ready  = 1'b1;
    rsp_direct.d_valid  = 1'b1;
    rsp_direct.d        = '0;
    rsp_direct.d.opcode = AccessAckData;
    rsp_direct.d.size   = 3'd2;
    rsp_direct.d.source = 2'd1;
    @(negedge clk);
    assert (fired()) else $error("source reused while outstanding -> src_unique fires");

    // ---- response without request, never accepted (d_ready low) ----
    phase_reset();
    @(negedge clk);
    use_direct          = 1'b1;
    req_direct          = '0;
    rsp_direct          = '0;
    req_direct.d_ready  = 1'b0;
    rsp_direct.d_valid  = 1'b1;
    rsp_direct.d        = '0;
    rsp_direct.d.opcode = AccessAckData;
    rsp_direct.d.size   = 3'd2;
    rsp_direct.d.source = 2'd1;
    repeat (4) @(posedge clk);
    assert (fired()) else $error("D response with no request -> d_resp_not_before_req fires");

    // Clear the illegal response, or the checker keeps reporting it.
    phase_reset();

    // ---- configs ----
    begin
      automatic tl_cfg_t ul8 = tl_ul_cfg(.data_width(8));
      automatic tl_cfg_t ul1 = tl_ul_cfg(.data_width(1));
      automatic tl_cfg_t uh = tl_uh_cfg(.data_width(4), .max_size(7));
      automatic tl_cfg_t bad_small = uh;
      automatic tl_cfg_t bad_max = uh;
      automatic tl_cfg_t bad_width = uh;
      // A TL-UL port with the size field of `uh`, and `uh` ports without atomics or with another
      // source width.
      automatic tl_cfg_t ul4 = tl_ul_cfg(.data_width(4), .size_width(3));
      automatic tl_cfg_t uh_plain = tl_uh_cfg(.data_width(4), .max_size(7), .atomics(1'b0));
      automatic tl_cfg_t uh_src = tl_uh_cfg(.data_width(4), .max_size(7), .mst_width(2));
      // A `uh` port whose atomics are at most 4 bytes, and a config with larger atomics than
      // messages.
      automatic tl_cfg_t uh_amo4 = tl_uh_cfg(.data_width(4), .max_size(7), .atomic_size(2));
      automatic tl_cfg_t bad_amo = uh;
      bad_small.MaxSize   = 1;
      bad_max.MaxSize     = 8;
      bad_width.DataWidth = 6;
      bad_amo.AtomicSize  = 8;
      assert ((ul8.SizeWidth == 2) &&
              (ul8.MaxSize == 3) &&
              (ul1.SizeWidth == 1) &&
              (ul1.MaxSize == 0) &&
              (uh.SizeWidth == 3) &&
              (uh.MaxSize == 7) &&
              (Cfg.SizeWidth == 3) &&
              (Cfg.MaxSize == 4))
        else $error("config constructors: UL8 %0d/%0d, UL1 %0d/%0d, UH %0d/%0d (SizeWidth/MaxSize)",
                    ul8.SizeWidth, ul8.MaxSize, ul1.SizeWidth, ul1.MaxSize, uh.SizeWidth,
                    uh.MaxSize);
      assert (!ul8.Atomics &&
              !ul8.Hints &&
              uh.Atomics &&
              uh.Hints &&
              !uh_plain.Atomics &&
              uh_plain.Hints)
        else $error("config constructors: TL-UL has no atomics and hints, TL-UH has both");
      assert ((ul8.AtomicSize == 0) &&
              (uh.AtomicSize == 7) &&
              (uh_plain.AtomicSize == 0) &&
              (uh_amo4.AtomicSize == 2) &&
              (tl_fragmenter_cfg(uh, 2).AtomicSize == 2) &&
              (tl_fragmenter_cfg(uh_amo4, 5).AtomicSize == 2) &&
              (tl_atomics_cfg(uh).AtomicSize == 0))
        else $error("AtomicSize: MaxSize by default, 0 without atomics, capped by a fragmenter");
      assert ((tl_level(ul8) == UL) &&
              (tl_level(uh) == UH) &&
              (tl_level(uh_plain) == UH) &&
              (tl_level(tl_uh_to_ul_cfg(uh)) == UL))
        else $error("tl_level: TL-UL only without bursts, atomics and hints");
      assert (tl_cfg_valid(ul8) &&
              tl_cfg_valid(ul1) &&
              tl_cfg_valid(uh) &&
              tl_cfg_valid(Cfg) &&
              !tl_cfg_valid(bad_small) &&
              !tl_cfg_valid(bad_max) &&
              !tl_cfg_valid(bad_width) &&
              !tl_cfg_valid(bad_amo))
        else $error(
            "tl_cfg_valid: MaxSize below a bus word or beyond SizeWidth, odd DataWidth, atomics above MaxSize"
        );
      assert (tl_cfg_fits(uh, uh) &&
              tl_cfg_fits(ul4, uh) &&
              tl_cfg_fits(uh_plain, uh) &&
              tl_cfg_fits(tl_atomics_cfg(uh), uh_plain) &&
              tl_cfg_fits(uh_amo4, uh) &&
              tl_cfg_fits(tl_uh_to_ul_cfg(uh), ul4))
        else $error("tl_cfg_fits: a link that sends no more than the port takes fits");
      assert (!tl_cfg_fits(uh, ul4) &&
              !tl_cfg_fits(uh, uh_plain) &&
              !tl_cfg_fits(tl_hint_term_cfg(uh), uh_plain) &&
              !tl_cfg_fits(tl_fragmenter_cfg(uh, 2), ul4) &&
              !tl_cfg_fits(uh, uh_src) &&
              !tl_cfg_fits(uh, uh_amo4) &&
              !tl_cfg_fits(tl_uh_to_ul_cfg(uh), tl_ul_cfg(.data_width(4))))
        else $error("tl_cfg_fits: bursts, atomics, hints or other widths do not fit");
    end

    $finish;
  end
endmodule
