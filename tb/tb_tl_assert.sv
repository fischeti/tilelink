// Self-test for the tl_assert protocol checker. Every phase runs in this one simulation and reports
// its own verdict through `tl_testcase`; the run exits non-zero if any phase fails.
//   * Positive phase : legal single-beat + burst traffic, plus legal valid-drop / payload-change
//                      while stalled -> the checker must stay silent.
//   * Negative phases: misaligned Get, control changed mid-burst, same-cycle source reuse, and a D
//                      response with no request -> the checker must fire for each.
// The checker is instantiated with `Fatal = 0` so a deliberate violation only logs and bumps
// `n_violations` instead of stopping the simulation, which is what lets the negative phases run
// back to back. The bus is reset between phases so each one starts from a clean checker state.
//
// The master BFM holds d_ready high continuously (a persistent response drain). The slave handles
// one operation at a time, so each send_msg naturally blocks on a_ready until the slave is free —
// this fully serializes transactions without any per-op fork/join.
`include "tilelink/typedef.svh"
`include "log.svh"

// Protocol-compliant slave supporting single- and multi-beat requests/responses, 1 op at a time.
// `stall_i` forces a_ready low to let the TB exercise legal-but-unaccepted A beats.
module tl_burst_slave #(
  parameter  tl_pkg::tl_cfg_t cfg   = tl_pkg::TlDefaultCfg,
  localparam type             req_t = `TL_REQ_T(cfg),
  localparam type             rsp_t = `TL_RSP_T(cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic stall_i,
  input  req_t req_i,
  output rsp_t rsp_o
);
  import tl_pkg::*;
  localparam int unsigned ByteW = cfg.DataWidth;

  typedef enum logic {S_REQ, S_RESP} st_e;
  st_e                      st_q;
  a_opcode_e                op_q;
  logic [cfg.SizeWidth-1:0] size_q;
  logic [cfg.MstWidth-1:0]  src_q;
  int unsigned              a_pending_q;  // request beats still to accept
  int unsigned              d_left_q;     // response beats still to send after the current one

  function automatic int unsigned resp_beats(a_opcode_e op, logic [cfg.SizeWidth-1:0] sz);
    return tl_num_beats(d_opcode_has_data(a_to_d_opcode(op)), int'(sz), ByteW);
  endfunction

  always_comb begin
    rsp_o         = '0;
    rsp_o.a_ready = rst_ni && (st_q == S_REQ) && !stall_i;
    if (st_q == S_RESP) begin
      rsp_o.d_valid  = 1'b1;
      rsp_o.d.opcode = a_to_d_opcode(op_q);
      rsp_o.d.size   = size_q;
      rsp_o.d.source = src_q;
      rsp_o.d.data   = 32'hA5A5_A5A5;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q <= S_REQ; a_pending_q <= 0; d_left_q <= 0;
      op_q <= PutFullData; size_q <= '0; src_q <= '0;
    end else begin
      case (st_q)
        S_REQ: if (req_i.a_valid && rsp_o.a_ready) begin
          if (a_pending_q == 0) begin
            // first beat of a message
            automatic int unsigned a_nb =
                tl_num_beats(a_opcode_has_data(req_i.a.opcode), int'(req_i.a.size), ByteW);
            op_q   <= req_i.a.opcode;
            size_q <= req_i.a.size;
            src_q  <= req_i.a.source;
            if (a_nb > 1) begin
              a_pending_q <= a_nb - 1;
            end else begin
              st_q     <= S_RESP;
              d_left_q <= resp_beats(req_i.a.opcode, req_i.a.size) - 1;
            end
          end else begin
            a_pending_q <= a_pending_q - 1;
            if (a_pending_q == 1) begin
              st_q     <= S_RESP;
              d_left_q <= resp_beats(op_q, size_q) - 1;
            end
          end
        end
        S_RESP: if (req_i.d_ready) begin
          if (d_left_q == 0) st_q <= S_REQ;
          else d_left_q <= d_left_q - 1;
        end
      endcase
    end
  end
endmodule

// Master BFM. The A channel and D-channel ready are driven from separate internal variables and
// combined in one continuous assign, so they never do a read-modify-write of the same `req_o`.
module tl_bfm #(
  parameter  tl_pkg::tl_cfg_t cfg      = tl_pkg::TlDefaultCfg,
  localparam type             req_t    = `TL_REQ_T(cfg),
  localparam type             rsp_t    = `TL_RSP_T(cfg),
  localparam type             chan_a_t = `TL_CHAN_A_T(cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  output req_t req_o,
  input  rsp_t rsp_i
);
  import tl_pkg::*;
  localparam int unsigned ByteW = cfg.DataWidth;

  chan_a_t drv_a;
  logic    drv_avalid;
  logic    drv_dready;
  assign req_o = '{a: drv_a, a_valid: drv_avalid, d_ready: drv_dready};

  // Idle: no A request, but always ready to accept (drain) D responses.
  task automatic reset();
    drv_a      <= '0;
    drv_avalid <= 1'b0;
    drv_dready <= 1'b1;
  endtask

  // Send a full request message (`a0` = constant control; data varies per beat).
  task automatic send_msg(input chan_a_t a0);
    automatic int unsigned nb = tl_num_beats(a_opcode_has_data(a0.opcode), int'(a0.size), ByteW);
    automatic chan_a_t a = a0;
    for (int unsigned i = 0; i < nb; i++) begin
      a.data     = a0.data + i;
      drv_a      <= a;
      drv_avalid <= 1'b1;
      @(posedge clk_i);
      while (!rsp_i.a_ready) @(posedge clk_i);
    end
    drv_avalid <= 1'b0;
    drv_a      <= '0;
  endtask

  // Like send_msg but ILLEGALLY changes a control field (address) on the beats after the first.
  task automatic send_msg_bad_const(input chan_a_t a0);
    automatic int unsigned nb = tl_num_beats(a_opcode_has_data(a0.opcode), int'(a0.size), ByteW);
    automatic chan_a_t a;
    for (int unsigned i = 0; i < nb; i++) begin
      a         = a0;
      a.data    = a0.data + i;
      if (i >= 1) a.address = a0.address ^ 32'h100;  // illegal mid-burst control change
      drv_a      <= a;
      drv_avalid <= 1'b1;
      @(posedge clk_i);
      while (!rsp_i.a_ready) @(posedge clk_i);
    end
    drv_avalid <= 1'b0;
    drv_a      <= '0;
  endtask

  // Present a beat for one cycle, then deassert valid regardless of acceptance (legal in TileLink).
  task automatic present_then_abort(input chan_a_t a);
    drv_a      <= a;
    drv_avalid <= 1'b1;
    @(posedge clk_i);
    drv_avalid <= 1'b0;
    drv_a      <= '0;
  endtask

  // Present a1, then change the payload to a2 while still valid (legal if the beat is not accepted).
  task automatic present_change_present(input chan_a_t a1, input chan_a_t a2);
    drv_a      <= a1;
    drv_avalid <= 1'b1;
    @(posedge clk_i);
    drv_a      <= a2;
    @(posedge clk_i);
    drv_avalid <= 1'b0;
    drv_a      <= '0;
  endtask
endmodule

module tb_tl_assert;
  import tl_pkg::*;
  import tl_tb::tl_testcase;
  localparam tl_cfg_t Cfg = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 2, SlvWidth: 1};
  `TL_TYPEDEF_ALL(tl, Cfg)

  logic clk = 0, rst_n = 0, force_stall = 0;
  always #5 clk = ~clk;

  logic    use_direct = 0;
  tl_req_t req, req_bfm, req_direct;
  tl_rsp_t rsp, rsp_slave, rsp_direct;
  assign req = use_direct ? req_direct : req_bfm;
  assign rsp = use_direct ? rsp_direct : rsp_slave;

  tl_burst_slave #(.cfg(Cfg)) i_dut (
    .clk_i(clk), .rst_ni(rst_n), .stall_i(force_stall), .req_i(req_bfm), .rsp_o(rsp_slave));

  tl_bfm #(.cfg(Cfg)) i_bfm (
    .clk_i(clk), .rst_ni(rst_n), .req_o(req_bfm), .rsp_i(rsp_slave));

  // Checker instantiated directly on the bus nets (see Phase-1 notes on `bind` under Verilator).
  // Fatal(0): this TB deliberately violates the protocol and inspects `n_violations` itself.
  tl_assert #(.cfg(Cfg), .Level(UH), .Fatal(1'b0), .LogStyle(`TL_DIM), .LogReset(`TL_RST))
      i_tl_assert (
    .clk_i(clk), .rst_ni(rst_n), .tl_req_i(req), .tl_rsp_i(rsp));

  function automatic logic [Cfg.DataWidth-1:0] mk_mask(logic [2:0] size, logic [31:0] addr);
    logic [Cfg.DataWidth-1:0] m;
    int unsigned              n, off;
    n   = 1 << size;
    off = addr % Cfg.DataWidth;
    m   = '0;
    for (int unsigned b = 0; b < Cfg.DataWidth; b++)
      if (b >= off && b < off + n) m[b] = 1'b1;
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

  // The slave is 1-deep and the BFM holds d_ready high, so send_msg blocks until the previous
  // operation's response has drained — transactions are naturally serialized.
  task automatic do_get(input logic [31:0] addr, input logic [2:0] size, input logic [1:0] source);
    i_bfm.send_msg(mk_get(addr, size, source));
  endtask

  task automatic do_put(input logic [31:0] addr, input logic [2:0] size, input logic [1:0] source);
    i_bfm.send_msg(mk_put(addr, size, source));
  endtask

  tl_testcase tc;

  // Violations counted up to the end of the previous phase, so each phase reads a delta.
  int unsigned n_seen = 0;

  // Did the checker fire since the last call? Consumes the count either way, so a phase never
  // inherits the violations of the one before it.
  function automatic bit fired();
    automatic bit f = (i_tl_assert.n_violations > n_seen);
    n_seen = i_tl_assert.n_violations;
    return f;
  endfunction

  // Return the bus to idle and pulse reset, so the checker's outstanding-source tracker and burst
  // FSMs start each phase clean. Everything is driven low before reset to keep `*_reset_valid_low`
  // happy.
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
    void'(fired());  // discard anything the transition itself produced
  endtask

  initial begin
    tc = new("tb_tl_assert");
    phase_reset();

    // ---- positive: legal valid-drop / payload-change while stalled, then real traffic ----
    force_stall = 1'b1;
    @(posedge clk);
    i_bfm.present_then_abort(mk_get(32'h0000_0040, 3'd2, 2'd1));
    i_bfm.present_change_present(mk_get(32'h0000_0010, 3'd0, 2'd1),
                                 mk_put(32'h0000_0014, 3'd2, 2'd2));
    force_stall = 1'b0;
    @(posedge clk);

    do_get(32'h0000_0040, 3'd2, 2'd1);  // aligned word Get
    do_put(32'h0000_0044, 3'd2, 2'd2);  // aligned word PutFullData
    do_get(32'h0000_0011, 3'd0, 2'd3);  // single-byte Get, lane 1

    do_put(32'h0000_0080, 3'd3, 2'd1);  // 8-byte Put   -> 2-beat A burst -> AccessAck
    do_get(32'h0000_0080, 3'd3, 2'd2);  // 8-byte Get   -> 2-beat AccessAckData burst
    do_put(32'h0000_0100, 3'd4, 2'd1);  // 16-byte Put  -> 4-beat A burst
    do_get(32'h0000_0100, 3'd4, 2'd3);  // 16-byte Get  -> 4-beat AccessAckData burst
    repeat (8) @(posedge clk);          // let the last response drain
    tc.check(!fired(), "legal traffic: single beats, bursts, stalled valid-drop -> silent");

    // ---- negative: a misaligned Get must trip a_addr_aligned ----
    phase_reset();
    do_get(32'h0000_0042, 3'd2, 2'd1);
    repeat (4) @(posedge clk);
    tc.check(fired(), "misaligned Get (addr 0x42, size 2) -> a_addr_aligned fires");

    // ---- negative: changing A control mid-burst must trip a_burst_const ----
    phase_reset();
    i_bfm.send_msg_bad_const(mk_put(32'h0000_0100, 3'd4, 2'd1));
    repeat (4) @(posedge clk);
    tc.check(fired(), "A control changed mid-burst -> a_burst_const fires");

    // ---- negative: reusing a source on its response cycle must trip src_unique ----
    phase_reset();
    use_direct         = 1'b1;
    req_direct         = '0;
    rsp_direct         = '0;
    req_direct.d_ready = 1'b1;

    req_direct.a       = mk_get(32'h0000_0200, 3'd2, 2'd1);
    req_direct.a_valid = 1'b1;
    rsp_direct.a_ready = 1'b1;
    @(posedge clk);

    req_direct.a        = mk_get(32'h0000_0204, 3'd2, 2'd1);
    req_direct.a_valid  = 1'b1;
    rsp_direct.a_ready  = 1'b1;
    rsp_direct.d_valid  = 1'b1;
    rsp_direct.d        = '0;
    rsp_direct.d.opcode = AccessAckData;
    rsp_direct.d.size   = 3'd2;
    rsp_direct.d.source = 2'd1;
    @(posedge clk);
    tc.check(fired(), "source reused while outstanding -> src_unique fires");

    // ---- negative: §4.2 — a D response first beat with NO matching request, and d_ready LOW so it
    // is only *valid*, never accepted. The valid-level check must still fire; the old
    // handshake-level one would have missed this. ----
    phase_reset();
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
    tc.check(fired(), "D response with no request -> d_resp_not_before_req fires");

    // Reset before finishing: the last phase leaves an illegal response asserted, and the checker
    // would otherwise keep reporting it around the summary line. `phase_reset` idles the bus and
    // holds `rst_ni` low, which disables the properties while everything settles.
    phase_reset();

    tc.finish();
  end

  // Safety timeout — always a failure, never a silent pass.
  initial begin
    #100us;
    tc.abort("timeout");
  end
endmodule
