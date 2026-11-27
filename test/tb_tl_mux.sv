// Test for `tl_mux` with four ports in front of one out-of-order `tl_sim_mem`, on TL-UH and TL-UL
// links.
//   * Each port has a random master (4 in flight) with its own 256-byte window and its own
//     scoreboard: data correct, every response back on the right port with the original source.
//   * Bursts (TL-UH) from several ports compete for A: they must not interleave (checker on the manager
//     port), and no beat is lost or duplicated.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_mux;
  import tl_pkg::*;
  import tl_test_pkg::*;
  import tl_tb_pkg::tl_testcase;

  // TL-UL links: single beats only.
  (* astli_sweep = "UL, UH" *)
  parameter tl_level_e Level = UH;

  localparam int unsigned NumPorts = 4;
  localparam tl_cfg_t     Cfg      = (Level == UL) ? tl_ul_cfg(.data_width(4), .mst_width(2)) :
                                     tl_uh_cfg(.data_width(4), .size_width(3), .mst_width(2));
  localparam tl_cfg_t     MstCfg   = tl_mux_cfg(Cfg, NumPorts);
  `TL_TYPEDEF_ALL(tl, Cfg)
  `TL_TYPEDEF_ALL(mst, MstCfg)

  localparam time         TCLK = 10ns;
  localparam time         TA   = 2ns; // drive delay
  localparam time         TT   = 8ns; // sample delay
  localparam int unsigned NTxn = 500; // requests per port
  localparam int unsigned Win  = 256; // bytes per port

  logic clk, rst_n;
  initial begin
    clk = 1'b0;
    forever #(TCLK / 2) clk = ~clk;
  end

  // ------------------------------------------------------------------------------------------------
  // DUT and slave
  // ------------------------------------------------------------------------------------------------

  tl_req_t [NumPorts-1:0] up_req;
  tl_rsp_t [NumPorts-1:0] up_rsp;
  mst_req_t dn_req;
  mst_rsp_t dn_rsp;

  tl_mux #(
    .Cfg     (Cfg),
    .NumPorts(NumPorts)
  ) i_dut (
    .clk_i     (clk),
    .rst_ni    (rst_n),
    .slv_reqs_i(up_req),
    .slv_rsps_o(up_rsp),
    .mst_req_o (dn_req),
    .mst_rsp_i (dn_rsp)
  );

  tl_sim_mem #(
    .Cfg           (MstCfg),
    .MaxOutstanding(4 * NumPorts),
    .OutOfOrder    (1'b1),
    .MaxStall      (4)
  ) i_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .inject_i(1'b0),
    .req_i   (dn_req),
    .rsp_o   (dn_rsp)
  );

  // Fatal(0) so the test can count violations.
  tl_assert #(
    .Cfg  (MstCfg),
    .Fatal(1'b0)
  ) i_chk_dn (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(dn_req),
    .tl_rsp_i(dn_rsp)
  );

  // ------------------------------------------------------------------------------------------------
  // One master, monitor and scoreboard per port
  // ------------------------------------------------------------------------------------------------

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) scoreboard_t;

  // Results per port, written when the port is done.
  bit          done[NumPorts];
  int unsigned up_viol[NumPorts];
  int unsigned sb_msgs[NumPorts];
  int unsigned sb_errors[NumPorts];
  int unsigned sb_pending[NumPorts];
  int unsigned sb_reord[NumPorts];

  for (genvar i = 0; i < NumPorts; i++) begin : gen_port
    tl_if #(
      .Cfg(Cfg)
    ) bus (
      .clk_i(clk)
    );

    tl_req_t req;
    tl_rsp_t rsp;
    `TL_ASSIGN_TO_REQ(req, bus)
    `TL_ASSIGN_FROM_RESP(bus, rsp)
    assign up_req[i] = req;
    assign rsp       = up_rsp[i];

    tl_assert #(
      .Cfg  (Cfg),
      .Fatal(1'b0)
    ) i_chk (
      .clk_i   (clk),
      .rst_ni  (rst_n),
      .tl_req_i(req),
      .tl_rsp_i(rsp)
    );
    assign up_viol[i] = i_chk.n_violations;

    // No two requests in flight overlap, so the scoreboard can predict every read.
    typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                             .AddrSpaceBytes(Win), .AddrBase(i * Win), .MaxOutstanding(4),
                             .NoAddrOverlap(1'b1), .MaxDStall(2)) master_t;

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
      @(posedge rst_n);
      @(posedge clk);

      mon.monitor();
      fork
        sb.run();
      join_none
      ;
      mst.run(NTxn); // returns after the last response
      repeat (20) @(posedge clk);

      sb_msgs[i]    = sb.n_msgs;
      sb_errors[i]  = sb.n_errors;
      sb_pending[i] = sb.n_pending();
      sb_reord[i]   = sb.n_reordered;
      done[i]       = 1'b1;
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Counters
  // ------------------------------------------------------------------------------------------------

  // Beats on both sides, and cycles where several ports want A.
  int unsigned up_a_beats, up_d_beats, dn_a_beats, dn_d_beats, n_a_contend;
  initial forever @(posedge clk) begin
    if (rst_n) begin
      automatic int unsigned n_a = 0, n_d = 0, n_req = 0;
      for (int unsigned i = 0; i < NumPorts; i++) begin
        n_a   += int'(up_req[i].a_valid && up_rsp[i].a_ready);
        n_d   += int'(up_rsp[i].d_valid && up_req[i].d_ready);
        n_req += int'(up_req[i].a_valid);
      end
      up_a_beats <= up_a_beats + n_a;
      up_d_beats <= up_d_beats + n_d;
      if (n_req > 1) n_a_contend <= n_a_contend + 1;
      if (dn_req.a_valid && dn_rsp.a_ready) dn_a_beats <= dn_a_beats + 1;
      if (dn_rsp.d_valid && dn_req.d_ready) dn_d_beats <= dn_d_beats + 1;
    end
  end

  function automatic int unsigned sum(input int unsigned v[NumPorts]);
    int unsigned s = 0;
    foreach (v[i]) s += v[i];
    return s;
  endfunction

  tl_testcase tc;

  initial begin
    tc    = new($sformatf("tb_tl_mux[Level=%s]", Level.name()));
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;

    foreach (done[i]) wait (done[i]);

    tc.check((sum(sb_errors) == 0) && (sum(sb_msgs) == NumPorts * NTxn) && (sum(sb_pending) == 0),
             $sformatf("%0d ports x %0d random memory ops -> scoreboards clean", NumPorts, NTxn),
             $sformatf("checked %0d/%0d/%0d/%0d messages, %0d errors", sb_msgs[0], sb_msgs[1],
                       sb_msgs[2], sb_msgs[3], sum(sb_errors)));
    tc.check(sum(sb_reord) > 0, "responses come back out of order",
             $sformatf("%0d reordered", sum(sb_reord)));
    tc.check((sum(up_viol) == 0) && (i_chk_dn.n_violations == 0), "checkers silent on all ports",
             $sformatf("%0d/%0d/%0d/%0d up, %0d down", up_viol[0], up_viol[1], up_viol[2],
                       up_viol[3], i_chk_dn.n_violations));
    tc.check((up_a_beats == dn_a_beats) && (up_d_beats == dn_d_beats),
             "beat counts match -> nothing lost or duplicated",
             $sformatf("A %0d/%0d, D %0d/%0d up/down", up_a_beats, dn_a_beats, up_d_beats,
                       dn_d_beats));
    tc.check(n_a_contend > 0, "several ports request at once -> A arbitrated",
             $sformatf("%0d cycles", n_a_contend));

    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #10ms;
    tc.abort("timeout");
  end
endmodule
