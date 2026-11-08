// Test for the monitor, scoreboard and `tl_sim_mem`.
//   * Random Get/Put traffic, 4 in flight, answered out of order by `tl_sim_mem`, once per seed: no
//     scoreboard errors, no violations, and some responses overtake older requests.
//   * One corrupted read response: the scoreboard reports it, `tl_assert` does not.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "log.svh"

module tb_tl_scoreboard;
  import tl_pkg::*;
  import tl_test_pkg::*;
  import tl_tb_pkg::tl_testcase;

  localparam tl_cfg_t Cfg = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 2, SlvWidth: 1};
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TCLK = 10ns;
  localparam time         TA   = 2ns; // drive delay
  localparam time         TT   = 8ns; // sample delay
  localparam int unsigned NTxn = 300; // requests per seed

  localparam int unsigned NumSeeds        = 8;
  localparam int unsigned Seeds[NumSeeds] = '{1, 2, 3, 4, 5, 6, 7, 8};

  logic clk, rst_n;
  initial begin
    clk = 1'b0;
    forever #(TCLK / 2) clk = ~clk;
  end

  logic inject;

  tl_if #(
    .Cfg(Cfg)
  ) bus (
    .clk_i(clk)
  );

  // Memory slave.
  tl_req_t mem_req;
  tl_rsp_t mem_rsp;
  `TL_ASSIGN_TO_REQ(mem_req, bus)
  `TL_ASSIGN_FROM_RESP(bus, mem_rsp)
  tl_sim_mem #(
    .Cfg           (Cfg),
    .MaxOutstanding(4),
    .OutOfOrder    (1'b1),
    .MaxStall      (4)
  ) i_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .inject_i(inject),
    .req_i   (mem_req),
    .rsp_o   (mem_rsp)
  );

  // Protocol checker. Fatal(0) so the test can count violations.
  tl_req_t chk_req;
  tl_rsp_t chk_rsp;
  `TL_ASSIGN_TO_REQ(chk_req, bus)
  `TL_ASSIGN_TO_RESP(chk_rsp, bus)
  tl_assert #(
    .Cfg     (Cfg),
    .Level   (UH),
    .Fatal   (1'b0),
    .LogStyle(`TL_DIM),
    .LogReset(`TL_RST)
  ) i_chk (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(chk_req),
    .tl_rsp_i(chk_rsp)
  );

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;

  // A 256-byte range makes reads hit earlier writes. No two requests in flight overlap.
  typedef tl_rand_master #(.Cfg(Cfg), .Level(UH), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                           .AddrSpaceBytes(256), .MaxOutstanding(4), .NoAddrOverlap(1'b1)) master_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) scoreboard_t;

  master_t     mst;
  monitor_t    mon;
  scoreboard_t sb;
  tl_testcase  tc;

  initial begin
    automatic int unsigned n_msgs0, n_beats0, n_errors0, n_viol0, n_reord0;
    automatic a_beat_t     rd;

    inject       = 1'b0;
    a_mbx        = new();
    d_mbx        = new();
    tc           = new("tb_tl_scoreboard");
    mst          = new(bus);
    mon          = new(bus, a_mbx, d_mbx);
    sb           = new(a_mbx, d_mbx);
    sb.log_style = `TL_DIM; // errors are expected in the last phase
    sb.log_reset = `TL_RST;
    mst.reset();
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    mon.monitor();
    fork
      sb.run();
    join_none
    ;

    // ---- random memory traffic, once per seed ----
    foreach (Seeds[i]) begin
      n_msgs0   = sb.n_msgs;
      n_beats0  = sb.n_beats;
      n_errors0 = sb.n_errors;
      n_viol0   = i_chk.n_violations;
      n_reord0  = sb.n_reordered;

      void'($urandom(Seeds[i]));
      mst.run(NTxn);
      repeat (20) @(posedge clk); // let the scoreboard catch up

      tc.check((sb.n_errors == n_errors0) &&
               (sb.n_msgs == n_msgs0 + NTxn) &&
               (sb.n_pending() == 0) &&
               (i_chk.n_violations == n_viol0) &&
               (sb.n_reordered > n_reord0),
               $sformatf("seed %0d: %0d random memory ops, out of order -> all clean", Seeds[i],
                         NTxn),
               $sformatf("checked %0d messages (%0d D beats), %0d reordered", sb.n_msgs - n_msgs0,
                         sb.n_beats - n_beats0, sb.n_reordered - n_reord0));
    end

    // ---- corrupted read response ----
    n_errors0 = sb.n_errors;
    n_viol0   = i_chk.n_violations;

    inject     = 1'b1;
    rd         = new;
    rd.opcode  = Get;
    rd.size    = 3'd2; // one 4-byte beat
    rd.source  = '0;   // nothing else in flight
    rd.address = 32'h0000_0020;
    rd.mask    = '1;
    mst.send_directed(rd);
    repeat (20) @(posedge clk);
    inject = 1'b0;

    tc.check((sb.n_errors > n_errors0) && (i_chk.n_violations == n_viol0),
             "corrupted read response -> scoreboard fires, protocol checker silent",
             $sformatf("%0d scoreboard errors, %0d protocol violations", sb.n_errors - n_errors0,
                       i_chk.n_violations - n_viol0));

    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #20ms;
    tc.abort("timeout");
  end
endmodule
