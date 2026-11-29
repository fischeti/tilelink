// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `tl_cdc`, once per swept manager-side clock period (`MstClkPs`, in ps). The
// subordinate side runs at 10 ns, so the sweep covers a faster, a nearly equal and a slower
// manager clock.
//   * A random master (4 in flight) on an out-of-order `tl_sim_mem` in the other domain, with a
//     scoreboard: data correct, checkers silent in both domains, no beat lost or duplicated.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_cdc;
  import tl_pkg::*;
  import tl_test_pkg::*;

  (* astli_sweep = "3100, 10300, 27000" *)
  parameter int unsigned MstClkPs = 10300;

  localparam tl_cfg_t Cfg = tl_uh_cfg(.data_width(4), .max_size(7), .mst_width(2));
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TA   = 2ns; // drive delay, subordinate side
  localparam time         TT   = 8ns; // sample delay, subordinate side
  localparam int unsigned NTxn = 500;

  // Subordinate side at 10 ns; a run that hangs fails after 2000000 of its cycles. The manager
  // clock starts 1.3 ns later, an unrelated phase. Each domain leaves reset at its own clock.
  logic slv_clk, mst_clk, slv_rst_n, mst_rst_n;
  chl_tb_clk_rst #(
    .ResetCycles(10),
    .MaxCycles  (2000000)
  ) i_slv_clk_rst (
    .clk_o (slv_clk),
    .rst_no(slv_rst_n)
  );
  chl_tb_clk_rst #(
    .HalfPeriod (MstClkPs / 2000.0),
    .Offset     (1.3),
    .ResetCycles(10)
  ) i_mst_clk_rst (
    .clk_o (mst_clk),
    .rst_no(mst_rst_n)
  );

  // ------------------------------------------------------------------------------------------------
  // Master -> DUT -> tl_sim_mem
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(Cfg)
  ) bus (
    .clk_i(slv_clk)
  );

  tl_req_t up_req, dn_req;
  tl_rsp_t up_rsp, dn_rsp;
  `TL_ASSIGN_TO_REQ(up_req, bus)
  `TL_ASSIGN_FROM_RESP(bus, up_rsp)

  tl_cdc #(
    .Cfg  (Cfg),
    .Depth(4)
  ) i_dut (
    .slv_clk_i (slv_clk),
    .slv_rst_ni(slv_rst_n),
    .slv_req_i (up_req),
    .slv_rsp_o (up_rsp),
    .mst_clk_i (mst_clk),
    .mst_rst_ni(mst_rst_n),
    .mst_req_o (dn_req),
    .mst_rsp_i (dn_rsp)
  );

  tl_sim_mem #(
    .Cfg           (Cfg),
    .MaxOutstanding(4),
    .OutOfOrder    (1'b1),
    .MaxStall      (4)
  ) i_mem (
    .clk_i   (mst_clk),
    .rst_ni  (mst_rst_n),
    .inject_i(1'b0),
    .req_i   (dn_req),
    .rsp_o   (dn_rsp)
  );

  // Fatal(0) so the test can count violations.
  tl_assert #(
    .Cfg  (Cfg),
    .Fatal(1'b0)
  ) i_chk_up (
    .clk_i   (slv_clk),
    .rst_ni  (slv_rst_n),
    .tl_req_i(up_req),
    .tl_rsp_i(up_rsp)
  );

  tl_assert #(
    .Cfg  (Cfg),
    .Fatal(1'b0)
  ) i_chk_dn (
    .clk_i   (mst_clk),
    .rst_ni  (mst_rst_n),
    .tl_req_i(dn_req),
    .tl_rsp_i(dn_rsp)
  );

  // Accepted beats per side, each counted in its own domain.
  int unsigned up_a_beats, up_d_beats, dn_a_beats, dn_d_beats;
  initial forever @(posedge slv_clk) begin
    if (slv_rst_n) begin
      if (up_req.a_valid && up_rsp.a_ready) up_a_beats++;
      if (up_rsp.d_valid && up_req.d_ready) up_d_beats++;
    end
  end
  initial forever @(posedge mst_clk) begin
    if (mst_rst_n) begin
      if (dn_req.a_valid && dn_rsp.a_ready) dn_a_beats++;
      if (dn_rsp.d_valid && dn_req.d_ready) dn_d_beats++;
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Agents
  // ------------------------------------------------------------------------------------------------

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  // No two requests in flight overlap, so the scoreboard can predict every read.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                           .AddrSpaceBytes(256), .MaxOutstanding(4), .NoAddrOverlap(1'b1),
                           .MaxDStall(2)) master_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) scoreboard_t;

  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;
  master_t            mst;
  monitor_t           mon;
  scoreboard_t        sb;

  initial begin
    a_mbx = new();
    d_mbx = new();
    mst   = new(bus);
    mon   = new(bus, a_mbx, d_mbx);
    sb    = new(a_mbx, d_mbx);
    mst.reset(); // idle before reset ends, so no `valid` is X
    wait (slv_rst_n && mst_rst_n);
    @(posedge slv_clk);

    mon.monitor();
    fork
      sb.run();
    join_none
    ;
    mst.run(NTxn); // returns after the last response
    #500ns;

    assert ((sb.n_errors == 0) &&
            (sb.n_msgs == NTxn) &&
            (sb.n_pending() == 0) &&
            (sb.n_reordered > 0))
      else $error("%0d memory ops: %0d messages checked, %0d reordered, %0d errors", NTxn,
                  sb.n_msgs, sb.n_reordered, sb.n_errors);
    assert ((i_chk_up.n_violations == 0) && (i_chk_dn.n_violations == 0))
      else $error("checkers silent in both domains: %0d up, %0d down", i_chk_up.n_violations,
                  i_chk_dn.n_violations);
    assert ((up_a_beats == dn_a_beats) && (up_d_beats == dn_d_beats))
      else $error("beats lost or duplicated: A %0d/%0d, D %0d/%0d up/down", up_a_beats, dn_a_beats,
                  up_d_beats, dn_d_beats);

    $finish;
  end
endmodule
