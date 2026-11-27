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
  import tl_tb_pkg::tl_testcase;

  (* astli_sweep = "3100, 10300, 27000" *)
  parameter int unsigned MstClkPs = 10300;

  localparam tl_cfg_t Cfg = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 2, SlvWidth: 1};
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TCLK = 10ns;
  localparam time         TA   = 2ns; // drive delay, subordinate side
  localparam time         TT   = 8ns; // sample delay, subordinate side
  localparam int unsigned NTxn = 500;

  logic slv_clk, mst_clk, slv_rst_n, mst_rst_n;
  initial begin
    slv_clk = 1'b0;
    forever #(TCLK / 2) slv_clk = ~slv_clk;
  end
  initial begin
    mst_clk = 1'b0;
    #1.3ns; // unrelated phase
    forever #(MstClkPs * 1ps / 2) mst_clk = ~mst_clk;
  end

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
    .Level(UH),
    .Fatal(1'b0)
  ) i_chk_up (
    .clk_i   (slv_clk),
    .rst_ni  (slv_rst_n),
    .tl_req_i(up_req),
    .tl_rsp_i(up_rsp)
  );

  tl_assert #(
    .Cfg  (Cfg),
    .Level(UH),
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
  typedef tl_rand_master #(.Cfg(Cfg), .Level(UH), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                           .AddrSpaceBytes(256), .MaxOutstanding(4), .NoAddrOverlap(1'b1),
                           .MaxDStall(2)) master_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) scoreboard_t;

  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;
  master_t            mst;
  monitor_t           mon;
  scoreboard_t        sb;
  tl_testcase         tc;

  // Both domains in reset together; each leaves it at its own clock edge.
  initial begin
    slv_rst_n = 1'b0;
    mst_rst_n = 1'b0;
    #100ns;
    fork
      @(posedge slv_clk) slv_rst_n = 1'b1;
      @(posedge mst_clk) mst_rst_n = 1'b1;
    join
  end

  initial begin
    tc    = new($sformatf("tb_tl_cdc[MstClkPs=%0d]", MstClkPs));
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

    tc.check((sb.n_errors == 0) &&
             (sb.n_msgs == NTxn) &&
             (sb.n_pending() == 0) &&
             (sb.n_reordered > 0),
             $sformatf("%0d random memory ops -> scoreboard clean", NTxn),
             $sformatf("checked %0d messages, %0d reordered, %0d errors", sb.n_msgs, sb.n_reordered,
                       sb.n_errors));
    tc.check((i_chk_up.n_violations == 0) && (i_chk_dn.n_violations == 0),
             "checkers silent in both domains",
             $sformatf("%0d up, %0d down", i_chk_up.n_violations, i_chk_dn.n_violations));
    tc.check((up_a_beats == dn_a_beats) && (up_d_beats == dn_d_beats),
             "beat counts match -> nothing lost or duplicated",
             $sformatf("A %0d/%0d, D %0d/%0d up/down", up_a_beats, dn_a_beats, up_d_beats,
                       dn_d_beats));

    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #20ms;
    tc.abort("timeout");
  end
endmodule
