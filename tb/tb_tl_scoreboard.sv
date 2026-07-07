// Phase 3 testbench for the tl_test scoreboard / monitor / golden-memory stack.
//   * A `tl_rand_master` (MemOpsOnly) issues legal random Get/Put/PutPartial traffic — single beats
//     and bursts — through the TB-only `TileLink` interface via the class `tl_driver`.
//   * The struct-ported `tl_sim_mem` golden slave answers, bridged onto the interface with the
//     `TL_ASSIGN_TO_REQ` / `TL_ASSIGN_FROM_RESP` macros (this exercises the struct->interface FROM_
//     direction the Phase-2 TB never did).
//   * A passive `tl_monitor` feeds a `tl_scoreboard` that keeps its own byte-accurate golden memory
//     and checks every response, end to end.
//   * A `tl_assert` checker bound on the same bus must stay silent throughout.
// The stimulus RNG is reseeded from `+SEED=<n>` so `tb/run_tl_scoreboard.sh` can sweep seeds.
// The `+INJECT` plusarg makes tl_sim_mem corrupt one read response, proving the scoreboard fires.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

module tb_tl_scoreboard;
  import tl_pkg::*;
  import tl_test::*;

  localparam tl_cfg_t Cfg = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 2, SlvWidth: 1};
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TCLK = 10ns;
  localparam time         TA   = 2ns;   // stimulus applied 2ns after the edge
  localparam time         TT   = 8ns;   // signals sampled 8ns into the cycle
  localparam int unsigned NTxn = 300;

  logic clk = 0, rst_n = 0;
  always #(TCLK/2) clk = ~clk;

  // The DV bus.
  TileLink #(.cfg(Cfg)) bus (.clk_i(clk));

  // Golden memory slave (struct-ported) bridged onto the interface: read A from the bus, drive D/
  // a_ready back onto it.
  tl_req_t mem_req;
  tl_rsp_t mem_rsp;
  `TL_ASSIGN_TO_REQ(mem_req, bus)
  `TL_ASSIGN_FROM_RESP(bus, mem_rsp)
  tl_sim_mem #(.cfg(Cfg)) i_mem (
    .clk_i(clk), .rst_ni(rst_n), .req_i(mem_req), .rsp_o(mem_rsp));

  // Protocol checker on the same bus (must stay silent).
  tl_req_t chk_req;
  tl_rsp_t chk_rsp;
  `TL_ASSIGN_TO_REQ(chk_req, bus)
  `TL_ASSIGN_TO_RESP(chk_rsp, bus)
  tl_assert #(.cfg(Cfg), .Level(UH)) i_chk (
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

  initial begin
    int seed;
    if ($value$plusargs("SEED=%d", seed)) begin
      void'($urandom(seed));
      $display("TB_TL_SCOREBOARD: seed=%0d", seed);
    end

    mst = new(bus);
    mon = new(bus, a_mbx, d_mbx);
    sb  = new(a_mbx, d_mbx);
    mst.reset();
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    mon.monitor();               // background A/D sampling loops
    fork sb.run(); join_none;    // background checking loop

    mst.run(NTxn);
    $display("TB_TL_SCOREBOARD: sent %0d messages, draining", NTxn);

    repeat (20) @(posedge clk);  // let the scoreboard drain the last response(s)
    sb.report(NTxn);
    $display("TB_TL_SCOREBOARD: done");
    $finish;
  end

  // Safety timeout.
  initial begin
    #2ms;
    $display("TB_TL_SCOREBOARD: TIMEOUT");
    $finish;
  end
endmodule
