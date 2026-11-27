// Test for `tl_fifo`, once per swept `Depth` (A and D alike).
//   * A random master (8 in flight, slow to take D) on an out-of-order `tl_sim_mem` that holds only
//     two requests, so both FIFOs fill: data correct, no beat lost, and each FIFO holds exactly
//     `Depth` beats at its fullest.
//   * One Get on a quiet bus: one cycle per channel, none for depth 0.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_fifo;
  import tl_pkg::*;
  import tl_test_pkg::*;
  import tl_tb_pkg::tl_testcase;

  (* astli_sweep = "0, 1, 4" *)
  parameter int unsigned Depth = 2;

  localparam tl_cfg_t Cfg = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 3, SlvWidth: 1};
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TCLK = 10ns;
  localparam time         TA   = 2ns; // drive delay
  localparam time         TT   = 8ns; // sample delay
  localparam int unsigned NTxn = 500;

  logic clk, rst_n;
  initial begin
    clk = 1'b0;
    forever #(TCLK / 2) clk = ~clk;
  end

  // ------------------------------------------------------------------------------------------------
  // Master -> DUT -> tl_sim_mem
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(Cfg)
  ) bus (
    .clk_i(clk)
  );

  tl_req_t up_req, dn_req;
  tl_rsp_t up_rsp, dn_rsp;
  `TL_ASSIGN_TO_REQ(up_req, bus)
  `TL_ASSIGN_FROM_RESP(bus, up_rsp)

  tl_fifo #(
    .Cfg   (Cfg),
    .ADepth(Depth),
    .DDepth(Depth)
  ) i_dut (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(up_req),
    .slv_rsp_o(up_rsp),
    .mst_req_o(dn_req),
    .mst_rsp_i(dn_rsp)
  );

  tl_sim_mem #(
    .Cfg           (Cfg),
    .MaxOutstanding(2),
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
    .Cfg  (Cfg),
    .Level(UH),
    .Fatal(1'b0)
  ) i_chk_up (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(up_req),
    .tl_rsp_i(up_rsp)
  );

  tl_assert #(
    .Cfg  (Cfg),
    .Level(UH),
    .Fatal(1'b0)
  ) i_chk_dn (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(dn_req),
    .tl_rsp_i(dn_rsp)
  );

  // ------------------------------------------------------------------------------------------------
  // Counters
  // ------------------------------------------------------------------------------------------------

  // Accepted beats per side, the most beats held per FIFO, and the cycle of the last beat per side.
  int unsigned cyc;
  int unsigned up_a_beats, dn_a_beats, up_d_beats, dn_d_beats, max_a_held, max_d_held;
  int unsigned up_a_cyc, dn_a_cyc, dn_d_cyc, up_d_cyc;
  initial forever @(posedge clk) begin
    cyc++;
    if (rst_n) begin
      if (up_req.a_valid && up_rsp.a_ready) begin
        up_a_beats++;
        up_a_cyc = cyc;
      end
      if (dn_req.a_valid && dn_rsp.a_ready) begin
        dn_a_beats++;
        dn_a_cyc = cyc;
      end
      if (dn_rsp.d_valid && dn_req.d_ready) begin
        dn_d_beats++;
        dn_d_cyc = cyc;
      end
      if (up_rsp.d_valid && up_req.d_ready) begin
        up_d_beats++;
        up_d_cyc = cyc;
      end
      if (up_a_beats - dn_a_beats > max_a_held) max_a_held = up_a_beats - dn_a_beats;
      if (dn_d_beats - up_d_beats > max_d_held) max_d_held = dn_d_beats - up_d_beats;
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Agents
  // ------------------------------------------------------------------------------------------------

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  // No two requests in flight overlap, so the scoreboard can predict every read.
  typedef tl_rand_master #(.Cfg(Cfg), .Level(UH), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                           .AddrSpaceBytes(256), .MaxOutstanding(8), .NoAddrOverlap(1'b1),
                           .MaxDStall(6)) master_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) scoreboard_t;

  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;
  master_t            mst;
  monitor_t           mon;
  scoreboard_t        sb;
  tl_testcase         tc;

  initial begin
    a_beat_t     rd;
    int unsigned lat;
    tc    = new($sformatf("tb_tl_fifo[Depth=%0d]", Depth));
    a_mbx = new();
    d_mbx = new();
    mst   = new(bus);
    mon   = new(bus, a_mbx, d_mbx);
    sb    = new(a_mbx, d_mbx);
    mst.reset(); // idle before reset ends, so no `valid` is X
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    mon.monitor();
    fork
      sb.run();
    join_none
    ;
    mst.run(NTxn); // returns after the last response
    repeat (20) @(posedge clk);

    tc.check((sb.n_errors == 0) &&
             (sb.n_msgs == NTxn) &&
             (sb.n_pending() == 0) &&
             (sb.n_reordered > 0),
             $sformatf("%0d random memory ops -> scoreboard clean", NTxn),
             $sformatf("checked %0d messages, %0d reordered, %0d errors", sb.n_msgs, sb.n_reordered,
                       sb.n_errors));
    tc.check((i_chk_up.n_violations == 0) && (i_chk_dn.n_violations == 0), "checkers silent",
             $sformatf("%0d up, %0d down", i_chk_up.n_violations, i_chk_dn.n_violations));
    tc.check((up_a_beats == dn_a_beats) && (up_d_beats == dn_d_beats),
             "beat counts match -> nothing lost or duplicated",
             $sformatf("A %0d/%0d, D %0d/%0d up/down", up_a_beats, dn_a_beats, up_d_beats,
                       dn_d_beats));
    tc.check((max_a_held == Depth) && (max_d_held == Depth),
             $sformatf("each FIFO holds at most %0d beats, and fills", Depth),
             $sformatf("A %0d, D %0d", max_a_held, max_d_held));

    // One Get on a quiet bus, taken as soon as it arrives.
    mst.max_d_stall = 0;
    rd         = new;
    rd.opcode  = Get;
    rd.size    = 3'd2; // one 4-byte beat
    rd.address = 32'h0000_0040;
    rd.mask    = '1;
    mst.send_directed(rd); // returns after the response
    repeat (2) @(posedge clk);
    lat = (Depth > 0) ? 1 : 0;
    tc.check((dn_a_cyc - up_a_cyc == lat) && (up_d_cyc - dn_d_cyc == lat),
             $sformatf("single Get on a quiet bus -> latency %0d per channel", lat),
             $sformatf("A %0d->%0d, D %0d->%0d (cycles)", up_a_cyc, dn_a_cyc, dn_d_cyc, up_d_cyc));

    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #10ms;
    tc.abort("timeout");
  end
endmodule
