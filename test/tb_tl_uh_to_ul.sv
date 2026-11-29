// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `tl_uh_to_ul`, once per swept `DataWidth` (bytes), with bursts of up to 32 bytes.
//   * Memory: a random master sends every TL-UH opcode, 4 in flight, into an out-of-order TL-UL
//     `tl_sim_mem`, with a scoreboard: data and atomics' old values correct, an atomic larger than
//     a beat denied, and every Intent answered with a HintAck. The TL-UL checker on the memory side
//     flags any burst, atomic or Intent there.
//   * Same-cycle responses: a random master on `tl_comb_slave`, which answers on the first A beat:
//     checkers silent.
//   * Directed: a 32-byte Put and Get reach the memory as single beats, a 32-byte Intent not at
//     all, and an add on the written data.
//   * A second converter on the TL-UL memory link is wires.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "tilelink/assertions.svh"

(* astli_test *)
module tb_tl_uh_to_ul;
  import tl_pkg::*;
  import tl_test_pkg::*;

  (* astli_sweep = "4, 8" *)
  parameter int unsigned DataWidth = 4;

  localparam tl_cfg_t Cfg    = tl_uh_cfg(.data_width(DataWidth), .mst_width(2), .max_size(5));
  localparam tl_cfg_t MstCfg = tl_uh_to_ul_cfg(Cfg);
  `TL_TYPEDEF_ALL(tl, Cfg)
  `TL_TYPEDEF_ALL(mst, MstCfg)

  // The manager port fits a TL-UL slave with the same size field.
  `TL_ASSERT_FITS(ul, MstCfg, tl_ul_cfg(.data_width(DataWidth), .mst_width(2), .size_width(3)))

  localparam time         TA    = 2ns;            // drive delay
  localparam time         TT    = 8ns;            // sample delay
  localparam int unsigned NTxn  = 1000;
  localparam int unsigned Beats = 32 / DataWidth; // beats of a 32-byte message

  logic clk, rst_n;
  // 10 ns clock; a run that hangs fails after 1000000 cycles.
  chl_tb_clk_rst #(
    .ResetCycles(4),
    .MaxCycles  (1000000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  // ------------------------------------------------------------------------------------------------
  // Master -> DUT -> tl_sim_mem
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(Cfg)
  ) bus (
    .clk_i(clk)
  );

  tl_req_t  up_req;
  tl_rsp_t  up_rsp;
  mst_req_t dn_req;
  mst_rsp_t dn_rsp;
  `TL_ASSIGN_TO_REQ(up_req, bus)
  `TL_ASSIGN_FROM_RESP(bus, up_rsp)

  tl_uh_to_ul #(
    .Cfg(Cfg)
  ) i_dut (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(up_req),
    .slv_rsp_o(up_rsp),
    .mst_req_o(dn_req),
    .mst_rsp_i(dn_rsp)
  );

  tl_sim_mem #(
    .Cfg           (MstCfg),
    .MaxOutstanding(4),
    .OutOfOrder    (1'b1),
    .MaxStall      (3)
  ) i_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .inject_i(1'b0),
    .req_i   (dn_req),
    .rsp_o   (dn_rsp)
  );

  // Fatal(0) so the test can count violations. The memory side is TL-UL.
  tl_assert #(
    .Cfg  (Cfg),
    .Fatal(1'b0)
  ) i_chk_up (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(up_req),
    .tl_rsp_i(up_rsp)
  );
  tl_assert #(
    .Cfg  (MstCfg),
    .Fatal(1'b0)
  ) i_chk_dn (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(dn_req),
    .tl_rsp_i(dn_rsp)
  );

  // On the TL-UL link the converter has nothing to do.
  mst_req_t ul_req;
  mst_rsp_t ul_rsp;

  tl_uh_to_ul #(
    .Cfg(MstCfg)
  ) i_dut_ul (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(dn_req),
    .slv_rsp_o(ul_rsp),
    .mst_req_o(ul_req),
    .mst_rsp_i(dn_rsp)
  );

  // Intents sent and HintAcks returned on the master side, messages at the memory, and cycles in
  // which the second converter changed a signal.
  int unsigned n_intent, n_hint_ack, n_dn_msgs, n_not_wires;
  initial forever @(posedge clk) begin
    if (rst_n) begin
      if ((ul_req !== dn_req) || (ul_rsp !== dn_rsp)) n_not_wires++;
      if (up_req.a_valid && up_rsp.a_ready && (up_req.a.opcode == Intent)) n_intent++;
      if (up_rsp.d_valid && up_req.d_ready && (up_rsp.d.opcode == HintAck)) n_hint_ack++;
      if (dn_req.a_valid && dn_rsp.a_ready) n_dn_msgs++; // one beat per message on TL-UL
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Same-cycle responses: master -> DUT -> tl_comb_slave
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(Cfg)
  ) comb_bus (
    .clk_i(clk)
  );

  tl_req_t  c_up_req;
  tl_rsp_t  c_up_rsp;
  mst_req_t c_dn_req;
  mst_rsp_t c_dn_rsp;
  `TL_ASSIGN_TO_REQ(c_up_req, comb_bus)
  `TL_ASSIGN_FROM_RESP(comb_bus, c_up_rsp)

  tl_uh_to_ul #(
    .Cfg(Cfg)
  ) i_dut_comb (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(c_up_req),
    .slv_rsp_o(c_up_rsp),
    .mst_req_o(c_dn_req),
    .mst_rsp_i(c_dn_rsp)
  );

  tl_comb_slave #(
    .Cfg(MstCfg)
  ) i_comb (
    .clk_i (clk),
    .rst_ni(rst_n),
    .req_i (c_dn_req),
    .rsp_o (c_dn_rsp)
  );

  tl_assert #(
    .Cfg  (Cfg),
    .Fatal(1'b0)
  ) i_chk_c_up (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(c_up_req),
    .tl_rsp_i(c_up_rsp)
  );
  tl_assert #(
    .Cfg  (MstCfg),
    .Fatal(1'b0)
  ) i_chk_c_dn (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(c_dn_req),
    .tl_rsp_i(c_dn_rsp)
  );

  // ------------------------------------------------------------------------------------------------
  // Agents
  // ------------------------------------------------------------------------------------------------

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  // Every opcode; a small range makes atomics hit earlier writes; no overlap in flight.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .AddrSpaceBytes(256), .MaxOutstanding(4),
                           .NoAddrOverlap(1'b1), .MaxDStall(2)) master_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) base_sb_t;

  // An atomic larger than a beat is denied.
  class scoreboard_t extends base_sb_t;
    function new(mailbox #(a_beat_t) a_mbx, mailbox #(d_beat_t) d_mbx);
      super.new(a_mbx, d_mbx);
    endfunction
    virtual function bit expect_denied(input a_beat_t a0);
      return a_opcode_is_atomic(a0.opcode) && (int'(a0.size) > $clog2(DataWidth));
    endfunction
  endclass

  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;
  master_t            mst, comb_mst;
  monitor_t           mon;
  scoreboard_t        sb;

  /// Send one request of `2**size` bytes at `addr`, every byte `value`, and wait for its response;
  /// the scoreboard checks it.
  task automatic send(
    input a_opcode_e   op,
    input logic [2:0]  param,
    input int unsigned size,
    input tl_addr_t    addr,
    input logic [7:0]  value
  );
    automatic a_beat_t b = new;
    b.opcode  = op;
    b.param   = param;
    b.size    = tl_size_t'(size);
    b.source  = '0;
    b.address = addr;
    b.mask    = '0;
    b.data    = '0;
    for (int unsigned i = 0; i < DataWidth; i++) begin
      if (((addr % DataWidth) <= i) && (i < (addr % DataWidth) + (1 << size))) begin
        b.mask[i]        = 1'b1;
        b.data[8*i +: 8] = value;
      end
    end
    mst.send_directed(b);
  endtask

  int unsigned n0;
  initial begin
    a_mbx    = new();
    d_mbx    = new();
    mst      = new(bus);
    comb_mst = new(comb_bus);
    mon      = new(bus, a_mbx, d_mbx);
    sb       = new(a_mbx, d_mbx);
    mst.reset(); // idle before reset ends, so no `valid` is X
    comb_mst.reset();
    wait (rst_n);
    @(posedge clk);

    mon.monitor();
    fork
      sb.run();
    join_none
    ;

    // ---- random traffic ----
    fork
      mst.run(NTxn); // returns after the last response
      comb_mst.run(NTxn);
    join
    repeat (20) @(posedge clk);

    // ---- directed: each line is checked by the scoreboard ----
    mst.max_d_stall = 0;
    n0 = n_dn_msgs;
    send(PutFullData, 0, 5, 'h100, 8'h5a);
    assert (n_dn_msgs - n0 == Beats)
      else $error("a 32-byte Put took %0d messages at the memory, not %0d", n_dn_msgs - n0, Beats);
    n0 = n_dn_msgs;
    send(Get, 0, 5, 'h100, 0);
    assert (n_dn_msgs - n0 == Beats)
      else $error("a 32-byte Get took %0d messages at the memory, not %0d", n_dn_msgs - n0, Beats);
    n0 = n_dn_msgs;
    send(Intent, 0, 5, 'h100, 0);
    assert (n_dn_msgs == n0) else $error("a 32-byte Intent reached the memory");
    // 0x5a + 1 in one byte: a Get and a Put at the memory, then the Get sees 0x5b.
    n0 = n_dn_msgs;
    send(ArithmeticData, ArithAdd, 0, 'h101, 8'h01);
    assert (n_dn_msgs - n0 == 2)
      else $error("an atomic took %0d messages at the memory, not 2", n_dn_msgs - n0);
    send(Get, 0, $clog2(DataWidth), 'h100, 0);
    repeat (5) @(posedge clk);

    assert ((sb.n_errors == 0) && (sb.n_pending() == 0) && (sb.n_msgs == NTxn + 5))
      else $error("scoreboard: %0d messages checked, %0d errors, %0d pending", sb.n_msgs,
                  sb.n_errors, sb.n_pending());
    assert ((i_chk_up.n_violations == 0) && (i_chk_dn.n_violations == 0))
      else $error("checkers: %0d master side, %0d memory side (TL-UL)", i_chk_up.n_violations,
                  i_chk_dn.n_violations);
    assert ((i_chk_c_up.n_violations == 0) && (i_chk_c_dn.n_violations == 0))
      else $error("same-cycle checkers: %0d master side, %0d slave side (TL-UL)",
                  i_chk_c_up.n_violations, i_chk_c_dn.n_violations);
    assert ((n_intent > 1) && (n_hint_ack == n_intent))
      else $error("%0d Intents sent, %0d HintAcks", n_intent, n_hint_ack);
    assert (n_not_wires == 0)
      else $error("the converter on the TL-UL link changed a signal in %0d cycles", n_not_wires);

    $finish;
  end
endmodule
