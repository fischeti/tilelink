// Testbench for `tl_cut`, the A/D register slice — the first synthesizable module in this repo.
//
// A cut is protocol-transparent, so it is verified by proving that inserting it changes nothing:
//   * Stress stack: `tl_rand_master` (4 outstanding) -> cut -> `tl_rand_slave` (out of order, random
//     ready/response back-pressure). A `tl_assert` on each side of the DUT must stay silent, the
//     master must drain every response (a lost or duplicated beat would hang it), and the handshake
//     counters on the two sides must agree beat for beat.
//   * Memory stack: `tl_rand_master` (MemOpsOnly) -> cut -> `tl_sim_mem`, struct to struct with no
//     interface in between, plus a monitor and scoreboard watching the master side. That checks the
//     payload end to end through the cut: every read must return what an earlier write put there.
//   * Latency phase: on a quiescent bus, one directed Get must reach the manager port at least one
//     cycle after the subordinate port accepted it, and its response likewise on the way back. A cut
//     that silently degenerated into wires would pass everything above; this is what catches it.
// All phases run in this one simulation and report through `tl_testcase`, so the run exits non-zero
// if any of them fails. The checkers use `Fatal = 0` so the testbench inspects their counts itself.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "log.svh"

module tb_tl_cut;
  import tl_pkg::*;
  import tl_test::*;
  import tl_tb::tl_testcase;

  localparam tl_cfg_t Cfg = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 2, SlvWidth: 1};
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TCLK    = 10ns;
  localparam time         TA      = 2ns;  // stimulus applied 2ns after the edge
  localparam time         TT      = 8ns;  // signals sampled 8ns into the cycle
  localparam int unsigned NStress = 300;  // random TL-UH messages through the stress stack
  localparam int unsigned NMem    = 300;  // random memory ops through the memory stack

  logic clk = 0, rst_n = 0;
  always #(TCLK/2) clk = ~clk;

  // Free-running cycle counter, for the latency phase below.
  int unsigned cyc = 0;
  always_ff @(posedge clk) cyc <= cyc + 1;

  // ------------------------------------------------------------------------------------------------
  // Stress stack: rand master -> cut -> rand slave, checked on both sides
  // ------------------------------------------------------------------------------------------------

  TileLink #(.cfg(Cfg)) up (.clk_i(clk));  // master side of the DUT
  TileLink #(.cfg(Cfg)) dn (.clk_i(clk));  // slave side of the DUT

  tl_req_t up_req, dn_req;
  tl_rsp_t up_rsp, dn_rsp;
  `TL_ASSIGN_TO_REQ(up_req, up)     // master's A + d_ready  -> subordinate port
  `TL_ASSIGN_FROM_RESP(up, up_rsp)  // subordinate port's D + a_ready -> master
  `TL_ASSIGN_FROM_REQ(dn, dn_req)   // manager port's A + d_ready -> slave
  `TL_ASSIGN_TO_RESP(dn_rsp, dn)    // slave's D + a_ready -> manager port

  tl_cut #(.cfg(Cfg)) i_dut_stress (
    .clk_i     (clk),
    .rst_ni    (rst_n),
    .slv_req_i (up_req),
    .slv_rsp_o (up_rsp),
    .mst_req_o (dn_req),
    .mst_rsp_i (dn_rsp)
  );

  // Fatal(0): the testbench checks `n_violations` itself, on both sides of the DUT.
  tl_assert #(.cfg(Cfg), .Level(UH), .Fatal(1'b0), .LogStyle(`TL_DIM), .LogReset(`TL_RST)) i_chk_up (
    .clk_i(clk), .rst_ni(rst_n), .tl_req_i(up_req), .tl_rsp_i(up_rsp));
  tl_assert #(.cfg(Cfg), .Level(UH), .Fatal(1'b0), .LogStyle(`TL_DIM), .LogReset(`TL_RST)) i_chk_dn (
    .clk_i(clk), .rst_ni(rst_n), .tl_req_i(dn_req), .tl_rsp_i(dn_rsp));

  // Handshake counters: a lossless, non-duplicating cut moves exactly as many beats out as in.
  int unsigned up_a_beats = 0, dn_a_beats = 0, up_d_beats = 0, dn_d_beats = 0;
  always_ff @(posedge clk) begin
    if (rst_n) begin
      if (up_req.a_valid && up_rsp.a_ready) up_a_beats <= up_a_beats + 1;
      if (dn_req.a_valid && dn_rsp.a_ready) dn_a_beats <= dn_a_beats + 1;
      if (up_rsp.d_valid && up_req.d_ready) up_d_beats <= up_d_beats + 1;
      if (dn_rsp.d_valid && dn_req.d_ready) dn_d_beats <= dn_d_beats + 1;
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Memory stack: rand master -> cut -> golden memory, with monitor + scoreboard on the master side
  // ------------------------------------------------------------------------------------------------

  TileLink #(.cfg(Cfg)) mup (.clk_i(clk));  // master side of the second DUT

  tl_req_t mup_req, mem_req;
  tl_rsp_t mup_rsp, mem_rsp;
  `TL_ASSIGN_TO_REQ(mup_req, mup)
  `TL_ASSIGN_FROM_RESP(mup, mup_rsp)

  // The manager port drives the golden memory directly, struct to struct — the first purely
  // struct-ported RTL-to-RTL connection in the repo, no interface and no assign macros in between.
  tl_cut #(.cfg(Cfg)) i_dut_mem (
    .clk_i     (clk),
    .rst_ni    (rst_n),
    .slv_req_i (mup_req),
    .slv_rsp_o (mup_rsp),
    .mst_req_o (mem_req),
    .mst_rsp_i (mem_rsp)
  );

  tl_sim_mem #(.cfg(Cfg)) i_mem (
    .clk_i(clk), .rst_ni(rst_n), .inject_i(1'b0), .req_i(mem_req), .rsp_o(mem_rsp));

  tl_assert #(.cfg(Cfg), .Level(UH), .Fatal(1'b0), .LogStyle(`TL_DIM), .LogReset(`TL_RST)) i_chk_mup (
    .clk_i(clk), .rst_ni(rst_n), .tl_req_i(mup_req), .tl_rsp_i(mup_rsp));
  tl_assert #(.cfg(Cfg), .Level(UH), .Fatal(1'b0), .LogStyle(`TL_DIM), .LogReset(`TL_RST)) i_chk_mem (
    .clk_i(clk), .rst_ni(rst_n), .tl_req_i(mem_req), .tl_rsp_i(mem_rsp));

  // Cycle of the most recent handshake on each side, for the latency phase.
  int unsigned mup_a_cyc = 0, mem_a_cyc = 0, mem_d_cyc = 0, mup_d_cyc = 0;
  always_ff @(posedge clk) begin
    if (rst_n) begin
      if (mup_req.a_valid && mup_rsp.a_ready) mup_a_cyc <= cyc;
      if (mem_req.a_valid && mem_rsp.a_ready) mem_a_cyc <= cyc;
      if (mem_rsp.d_valid && mem_req.d_ready) mem_d_cyc <= cyc;
      if (mup_rsp.d_valid && mup_req.d_ready) mup_d_cyc <= cyc;
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Agents
  // ------------------------------------------------------------------------------------------------

  typedef tl_a_beat #(.cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.cfg(Cfg)) d_beat_t;
  mailbox #(a_beat_t) a_mbx = new();
  mailbox #(d_beat_t) d_mbx = new();

  // Stress stack: 4 outstanding against an out-of-order slave that stalls both channels.
  typedef tl_rand_master #(.cfg(Cfg), .Level(UH), .TA(TA), .TT(TT), .MaxOutstanding(4)) stress_mst_t;
  typedef tl_rand_slave  #(.cfg(Cfg), .TA(TA), .TT(TT), .MaxOutstanding(4), .OutOfOrder(1)) slave_t;
  // Memory stack: the golden-memory scoreboard predicts in-order, single-outstanding responses, and a
  // 256-byte window makes Puts and Gets collide so read-back is actually checked.
  typedef tl_rand_master #(.cfg(Cfg), .Level(UH), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                           .AddrSpaceBytes(256), .MaxOutstanding(1)) mem_mst_t;
  typedef tl_monitor    #(.cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.cfg(Cfg))                   scoreboard_t;

  stress_mst_t mst;
  slave_t      slv;
  mem_mst_t    mem_mst;
  monitor_t    mon;
  scoreboard_t sb;
  tl_testcase  tc;

  initial begin
    automatic int unsigned n_msgs0, n_errors0;
    automatic a_beat_t     rd;

    tc      = new("tb_tl_cut");
    mst     = new(up);
    slv     = new(dn);
    mem_mst = new(mup);
    mon     = new(mup, a_mbx, d_mbx);
    sb      = new(a_mbx, d_mbx);

    // Idle every agent before reset is released, so neither stack ever presents an X-valued `valid`.
    mst.reset();
    slv.reset();
    mem_mst.reset();
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    mon.monitor();            // background A/D sampling on the memory stack's master side
    fork sb.run(); join_none; // background checking loop
    fork slv.run(); join_none;  // serve the stress stack forever

    // ---- random TL-UH traffic through the cut, checked on both sides ----
    mst.run(NStress);           // returns only once every response has been drained
    repeat (10) @(posedge clk);
    tc.check((i_chk_up.n_violations == 0) && (i_chk_dn.n_violations == 0),
             $sformatf("%0d random TL-UH messages, 4 outstanding -> checkers silent both sides",
                       NStress),
             $sformatf("%0d/%0d violations up/down", i_chk_up.n_violations, i_chk_dn.n_violations));
    tc.check((up_a_beats > 0) && (up_a_beats == dn_a_beats) && (up_d_beats == dn_d_beats),
             "beat counts match on both sides -> nothing lost or duplicated",
             $sformatf("A %0d/%0d, D %0d/%0d up/down",
                       up_a_beats, dn_a_beats, up_d_beats, dn_d_beats));

    // ---- payload integrity end to end: read back what was written, through the cut ----
    n_msgs0   = sb.n_msgs;
    n_errors0 = sb.n_errors;
    void'($urandom(1));
    mem_mst.run(NMem);
    repeat (20) @(posedge clk);
    tc.check((sb.n_errors == n_errors0) && (sb.n_msgs == n_msgs0 + NMem) &&
             (i_chk_mup.n_violations == 0) && (i_chk_mem.n_violations == 0),
             $sformatf("%0d memory ops through the cut -> scoreboard + checkers clean", NMem),
             $sformatf("checked %0d messages, %0d scoreboard errors",
                       sb.n_msgs - n_msgs0, sb.n_errors - n_errors0));

    // ---- latency: the cut must register both channels, not pass them through ----
    rd         = new;
    rd.opcode  = Get;
    rd.size    = 3'd2;            // one 4-byte beat...
    rd.source  = '0;              // ...MaxOutstanding(1) leaves source 0 the only legal ID
    rd.address = 32'h0000_0040;   // inside the traffic window, aligned
    rd.mask    = '1;              // natural mask for a full-width aligned access
    mem_mst.send_directed(rd);    // blocks until the response has been drained
    repeat (2) @(posedge clk);
    tc.check((mem_a_cyc > mup_a_cyc) && (mup_d_cyc > mem_d_cyc),
             "single Get on a quiescent bus -> both channels registered, not combinational",
             $sformatf("A %0d->%0d, D %0d->%0d (cycles)",
                       mup_a_cyc, mem_a_cyc, mem_d_cyc, mup_d_cyc));

    tc.finish();
  end

  // Safety timeout — always a failure, never a silent pass.
  initial begin
    #10ms;
    tc.abort("timeout");
  end
endmodule
