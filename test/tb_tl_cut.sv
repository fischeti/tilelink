// Test for `tl_cut`.
//   * Random master (4 in flight) -> cut -> out-of-order random slave: no violations on either side,
//     and the same number of beats on both sides.
//   * Random master -> cut -> `tl_sim_mem`, with a scoreboard: read data is correct.
//   * One Get: both channels take at least one cycle through the cut. Without this check, plain
//     wires would pass the test.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "log.svh"

module tb_tl_cut;
  import tl_pkg::*;
  import tl_test_pkg::*;
  import tl_tb_pkg::tl_testcase;

  localparam tl_cfg_t Cfg = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 2, SlvWidth: 1};
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TCLK    = 10ns;
  localparam time         TA      = 2ns; // drive delay
  localparam time         TT      = 8ns; // sample delay
  localparam int unsigned NStress = 300; // requests in the random test
  localparam int unsigned NMem    = 300; // requests in the memory test

  logic clk, rst_n;
  initial begin
    clk = 1'b0;
    forever #(TCLK / 2) clk = ~clk;
  end

  // Cycle counter for the latency check.
  int unsigned cyc;
  always_ff @(posedge clk) cyc <= cyc + 1;

  // ------------------------------------------------------------------------------------------------
  // Random test: master -> cut -> slave
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(Cfg)
  ) up (
    .clk_i(clk)
  ); // master side
  tl_if #(
    .Cfg(Cfg)
  ) dn (
    .clk_i(clk)
  ); // slave side

  tl_req_t up_req, dn_req;
  tl_rsp_t up_rsp, dn_rsp;
  `TL_ASSIGN_TO_REQ(up_req, up)
  `TL_ASSIGN_FROM_RESP(up, up_rsp)
  `TL_ASSIGN_FROM_REQ(dn, dn_req)
  `TL_ASSIGN_TO_RESP(dn_rsp, dn)

  tl_cut #(
    .Cfg(Cfg)
  ) i_dut_stress (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(up_req),
    .slv_rsp_o(up_rsp),
    .mst_req_o(dn_req),
    .mst_rsp_i(dn_rsp)
  );

  // One checker per side. Fatal(0) so the test can count violations.
  tl_assert #(
    .Cfg     (Cfg),
    .Level   (UH),
    .Fatal   (1'b0),
    .LogStyle(`TL_DIM),
    .LogReset(`TL_RST)
  ) i_chk_up (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(up_req),
    .tl_rsp_i(up_rsp)
  );
  tl_assert #(
    .Cfg     (Cfg),
    .Level   (UH),
    .Fatal   (1'b0),
    .LogStyle(`TL_DIM),
    .LogReset(`TL_RST)
  ) i_chk_dn (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(dn_req),
    .tl_rsp_i(dn_rsp)
  );

  // Accepted beats per side. Must match.
  int unsigned up_a_beats, dn_a_beats, up_d_beats, dn_d_beats;
  always_ff @(posedge clk) begin
    if (rst_n) begin
      if (up_req.a_valid && up_rsp.a_ready) up_a_beats <= up_a_beats + 1;
      if (dn_req.a_valid && dn_rsp.a_ready) dn_a_beats <= dn_a_beats + 1;
      if (up_rsp.d_valid && up_req.d_ready) up_d_beats <= up_d_beats + 1;
      if (dn_rsp.d_valid && dn_req.d_ready) dn_d_beats <= dn_d_beats + 1;
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Memory test: master -> cut -> tl_sim_mem, scoreboard on the master side
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(Cfg)
  ) mup (
    .clk_i(clk)
  ); // master side

  tl_req_t mup_req, mem_req;
  tl_rsp_t mup_rsp, mem_rsp;
  `TL_ASSIGN_TO_REQ(mup_req, mup)
  `TL_ASSIGN_FROM_RESP(mup, mup_rsp)

  // The cut connects to the memory directly with structs.
  tl_cut #(
    .Cfg(Cfg)
  ) i_dut_mem (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(mup_req),
    .slv_rsp_o(mup_rsp),
    .mst_req_o(mem_req),
    .mst_rsp_i(mem_rsp)
  );

  tl_sim_mem #(
    .Cfg(Cfg)
  ) i_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .inject_i(1'b0),
    .req_i   (mem_req),
    .rsp_o   (mem_rsp)
  );

  tl_assert #(
    .Cfg     (Cfg),
    .Level   (UH),
    .Fatal   (1'b0),
    .LogStyle(`TL_DIM),
    .LogReset(`TL_RST)
  ) i_chk_mup (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(mup_req),
    .tl_rsp_i(mup_rsp)
  );
  tl_assert #(
    .Cfg     (Cfg),
    .Level   (UH),
    .Fatal   (1'b0),
    .LogStyle(`TL_DIM),
    .LogReset(`TL_RST)
  ) i_chk_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(mem_req),
    .tl_rsp_i(mem_rsp)
  );

  // Cycle of the last accepted beat on each side.
  int unsigned mup_a_cyc, mem_a_cyc, mem_d_cyc, mup_d_cyc;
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

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;

  // Random test: 4 in flight, out-of-order slave.
  typedef tl_rand_master #(.Cfg(Cfg), .Level(UH), .TA(TA), .TT(TT), .MaxOutstanding(4)) stress_mst_t;
  typedef tl_rand_slave #(.Cfg(Cfg), .TA(TA), .TT(TT), .MaxOutstanding(4), .OutOfOrder(1)) slave_t;
  // Memory test: one in flight for the scoreboard; a 256-byte range makes reads hit earlier writes.
  typedef tl_rand_master #(.Cfg(Cfg), .Level(UH), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                           .AddrSpaceBytes(256), .MaxOutstanding(1)) mem_mst_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) scoreboard_t;

  stress_mst_t mst;
  slave_t      slv;
  mem_mst_t    mem_mst;
  monitor_t    mon;
  scoreboard_t sb;
  tl_testcase  tc;

  initial begin
    automatic int unsigned n_msgs0, n_errors0;
    automatic a_beat_t     rd;

    a_mbx   = new();
    d_mbx   = new();
    tc      = new("tb_tl_cut");
    mst     = new(up);
    slv     = new(dn);
    mem_mst = new(mup);
    mon     = new(mup, a_mbx, d_mbx);
    sb      = new(a_mbx, d_mbx);

    // Idle all agents before reset ends, so no `valid` is X.
    mst.reset();
    slv.reset();
    mem_mst.reset();
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    mon.monitor();
    fork
      sb.run();
    join_none
    ;
    fork
      slv.run();
    join_none
    ;

    // ---- random traffic ----
    mst.run(NStress); // returns after the last response
    repeat (10) @(posedge clk);
    tc.check((i_chk_up.n_violations == 0) && (i_chk_dn.n_violations == 0),
             $sformatf("%0d random TL-UH messages, 4 outstanding -> checkers silent both sides",
                       NStress),
             $sformatf("%0d/%0d violations up/down", i_chk_up.n_violations, i_chk_dn.n_violations));
    tc.check((up_a_beats > 0) && (up_a_beats == dn_a_beats) && (up_d_beats == dn_d_beats),
             "beat counts match on both sides -> nothing lost or duplicated",
             $sformatf("A %0d/%0d, D %0d/%0d up/down", up_a_beats, dn_a_beats, up_d_beats,
                       dn_d_beats));

    // ---- memory traffic ----
    n_msgs0   = sb.n_msgs;
    n_errors0 = sb.n_errors;
    void'($urandom(1));
    mem_mst.run(NMem);
    repeat (20) @(posedge clk);
    tc.check((sb.n_errors == n_errors0) &&
             (sb.n_msgs == n_msgs0 + NMem) &&
             (i_chk_mup.n_violations == 0) &&
             (i_chk_mem.n_violations == 0),
             $sformatf("%0d memory ops through the cut -> scoreboard + checkers clean", NMem),
             $sformatf("checked %0d messages, %0d scoreboard errors", sb.n_msgs - n_msgs0,
                       sb.n_errors - n_errors0));

    // ---- latency: both channels are registered ----
    rd         = new;
    rd.opcode  = Get;
    rd.size    = 3'd2; // one 4-byte beat
    rd.source  = '0;   // the only source ID in use
    rd.address = 32'h0000_0040;
    rd.mask    = '1;
    mem_mst.send_directed(rd); // returns after the response
    repeat (2) @(posedge clk);
    tc.check((mem_a_cyc > mup_a_cyc) && (mup_d_cyc > mem_d_cyc),
             "single Get on a quiescent bus -> both channels registered, not combinational",
             $sformatf("A %0d->%0d, D %0d->%0d (cycles)", mup_a_cyc, mem_a_cyc, mem_d_cyc,
                       mup_d_cyc));

    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #10ms;
    tc.abort("timeout");
  end
endmodule
