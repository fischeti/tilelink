// Phase 3 testbench for the tl_test scoreboard / monitor / golden-memory stack.
//   * A `tl_rand_master` (MemOpsOnly) issues legal random Get/Put/PutPartial traffic — single beats
//     and bursts — through the TB-only `TileLink` interface via the class `tl_driver`.
//   * The struct-ported `tl_sim_mem` golden slave answers, bridged onto the interface with the
//     `TL_ASSIGN_TO_REQ` / `TL_ASSIGN_FROM_RESP` macros (this exercises the struct->interface FROM_
//     direction the Phase-2 TB never did).
//   * A passive `tl_monitor` feeds a `tl_scoreboard` that keeps its own byte-accurate golden memory
//     and checks every response, end to end.
//   * A `tl_assert` checker bound on the same bus must stay silent throughout.
// All phases run in this one simulation and report through `tl_testcase`, so the run exits non-zero
// if any fails: one batch of random traffic per seed in `Seeds` (the RNG is reseeded between them,
// while the memory and the scoreboard's golden copy keep accumulating), then a final phase that
// raises `inject_i` so tl_sim_mem corrupts one read response — the scoreboard must catch it while
// the protocol checker stays silent, since a data error is not a protocol error.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "log.svh"

module tb_tl_scoreboard;
  import tl_pkg::*;
  import tl_test::*;
  import tl_tb::tl_testcase;

  localparam tl_cfg_t Cfg = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 2, SlvWidth: 1};
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TCLK = 10ns;
  localparam time         TA   = 2ns;   // stimulus applied 2ns after the edge
  localparam time         TT   = 8ns;   // signals sampled 8ns into the cycle
  localparam int unsigned NTxn = 300;   // random messages per seed

  // Fixed seed list: every batch is a different random stream, and the whole run stays reproducible.
  localparam int unsigned NumSeeds       = 8;
  localparam int unsigned Seeds[NumSeeds] = '{1, 2, 3, 4, 5, 6, 7, 8};

  logic clk = 0, rst_n = 0;
  always #(TCLK/2) clk = ~clk;

  // Drives the golden memory's self-test corruption hook; raised for the final phase only.
  logic inject = 1'b0;

  // The DV bus.
  TileLink #(.cfg(Cfg)) bus (.clk_i(clk));

  // Golden memory slave (struct-ported) bridged onto the interface: read A from the bus, drive D/
  // a_ready back onto it.
  tl_req_t mem_req;
  tl_rsp_t mem_rsp;
  `TL_ASSIGN_TO_REQ(mem_req, bus)
  `TL_ASSIGN_FROM_RESP(bus, mem_rsp)
  tl_sim_mem #(.cfg(Cfg)) i_mem (
    .clk_i(clk), .rst_ni(rst_n), .inject_i(inject), .req_i(mem_req), .rsp_o(mem_rsp));

  // Protocol checker on the same bus (must stay silent).
  tl_req_t chk_req;
  tl_rsp_t chk_rsp;
  `TL_ASSIGN_TO_REQ(chk_req, bus)
  `TL_ASSIGN_TO_RESP(chk_rsp, bus)
  // Fatal(0): the TB checks `n_violations` itself, including that the injected *data* error below
  // leaves the protocol checker untouched.
  tl_assert #(.cfg(Cfg), .Level(UH), .Fatal(1'b0), .LogStyle(`TL_DIM), .LogReset(`TL_RST)) i_chk (
    .clk_i(clk), .rst_ni(rst_n), .tl_req_i(chk_req), .tl_rsp_i(chk_rsp));

  typedef tl_a_beat #(.cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.cfg(Cfg)) d_beat_t;
  mailbox #(a_beat_t) a_mbx = new();
  mailbox #(d_beat_t) d_mbx = new();

  // Confine traffic to a small window so Puts and Gets collide and the scoreboard actually verifies
  // write-then-read-back (not just reads of never-written, all-zero locations).
  // MaxOutstanding(1): the golden-memory scoreboard predicts read data assuming in-order,
  // single-outstanding responses (a source-keyed multi-outstanding scoreboard is future work).
  typedef tl_rand_master #(.cfg(Cfg), .Level(UH), .TA(TA), .TT(TT),
                           .MemOpsOnly(1'b1), .AddrSpaceBytes(256), .MaxOutstanding(1)) master_t;
  typedef tl_monitor     #(.cfg(Cfg), .TA(TA), .TT(TT))                                monitor_t;
  typedef tl_scoreboard  #(.cfg(Cfg))                                                  scoreboard_t;

  master_t     mst;
  monitor_t    mon;
  scoreboard_t sb;
  tl_testcase  tc;

  initial begin
    automatic int unsigned n_msgs0, n_beats0, n_errors0, n_viol0;
    automatic a_beat_t     rd;

    tc  = new("tb_tl_scoreboard");
    mst = new(bus);
    mon = new(bus, a_mbx, d_mbx);
    sb  = new(a_mbx, d_mbx);
    sb.log_style = `TL_DIM;  // dim the mismatch lines: expected in the injection phase
    sb.log_reset = `TL_RST;
    mst.reset();
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    mon.monitor();               // background A/D sampling loops
    fork sb.run(); join_none;    // background checking loop

    // ---- positive: one batch of random memory ops per seed ----
    foreach (Seeds[i]) begin
      n_msgs0   = sb.n_msgs;
      n_beats0  = sb.n_beats;
      n_errors0 = sb.n_errors;
      n_viol0   = i_chk.n_violations;

      void'($urandom(Seeds[i]));
      mst.run(NTxn);
      repeat (20) @(posedge clk);  // let the scoreboard drain the last response(s)

      tc.check((sb.n_errors == n_errors0) && (sb.n_msgs == n_msgs0 + NTxn) &&
               (i_chk.n_violations == n_viol0),
               $sformatf("seed %0d: %0d random memory ops -> scoreboard + checker clean",
                         Seeds[i], NTxn),
               $sformatf("checked %0d messages (%0d D beats)",
                         sb.n_msgs - n_msgs0, sb.n_beats - n_beats0));
    end

    // ---- negative: a corrupted read response must be caught by the scoreboard, and only by it ----
    n_errors0 = sb.n_errors;
    n_viol0   = i_chk.n_violations;

    inject      = 1'b1;             // arm the one-shot corruption in the golden memory
    rd          = new;
    rd.opcode   = Get;
    rd.size     = 3'd2;             // one 4-byte beat...
    rd.source   = '0;               // ...MaxOutstanding(1) leaves source 0 the only legal ID
    rd.address  = 32'h0000_0020;    // inside the 256-byte traffic window, aligned
    rd.mask     = '1;               // natural mask for a full-width aligned access
    mst.send_directed(rd);
    repeat (20) @(posedge clk);
    inject      = 1'b0;

    tc.check((sb.n_errors > n_errors0) && (i_chk.n_violations == n_viol0),
             "corrupted read response -> scoreboard fires, protocol checker silent",
             $sformatf("%0d scoreboard errors, %0d protocol violations",
                       sb.n_errors - n_errors0, i_chk.n_violations - n_viol0));

    tc.finish();
  end

  // Safety timeout — always a failure, never a silent pass.
  initial begin
    #20ms;
    tc.abort("timeout");
  end
endmodule
