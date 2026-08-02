// Phase 2 testbench for the `tl_test` DV layer.
//   * A `tl_rand_master` issues legal random A messages (TL-UH: single beats + bursts, atomics,
//     hints) with up to 4 outstanding, and drains their responses; a `tl_rand_slave` answers with
//     protocol-correct D — out of order — and random ready back-pressure. Both talk through the
//     TB-only `TileLink` interface via a class `tl_driver` — the AXI-style virtual-interface idiom.
//     The bound checker's in-flight-source tracker validates that the concurrent, reordered traffic
//     stays protocol-legal.
//   * The struct-ported `tl_assert` checker is bound onto the same bus by bridging the interface to
//     `req_t`/`rsp_t` with the `TL_ASSIGN_TO_*` macros from assign.svh. On legal traffic it stays
//     silent; a final phase drives one misaligned Get to prove the whole path still fires.
// Both phases run in this one simulation and report through `tl_testcase`, so the run exits non-zero
// if either fails. The checker uses `Fatal = 0` so the deliberate violation is counted, not fatal.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "log.svh"

module tb_tl_driver;
  import tl_pkg::*;
  import tl_test::*;
  import tl_tb::tl_testcase;

  localparam tl_cfg_t Cfg = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 2, SlvWidth: 1};
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time TCLK = 10ns;
  localparam time TA   = 2ns;   // stimulus applied 2ns after the edge
  localparam time TT   = 8ns;   // signals sampled 8ns into the cycle

  logic clk = 0, rst_n = 0;
  always #(TCLK/2) clk = ~clk;

  // The DV bus. RTL would stay struct-ported and bridge in with TL_ASSIGN_*; here the only
  // struct-ported consumer is the checker below.
  TileLink #(.cfg(Cfg)) bus (.clk_i(clk));

  // Bridge the interface to structs for the bound checker (exercises assign.svh TO_ macros).
  tl_req_t mon_req;
  tl_rsp_t mon_rsp;
  `TL_ASSIGN_TO_REQ(mon_req, bus)
  `TL_ASSIGN_TO_RESP(mon_rsp, bus)

  // Fatal(0): the negative phase violates the protocol on purpose and the TB inspects the count.
  tl_assert #(.cfg(Cfg), .Level(UH), .Fatal(1'b0), .LogStyle(`TL_DIM), .LogReset(`TL_RST)) i_chk (
    .clk_i(clk), .rst_ni(rst_n), .tl_req_i(mon_req), .tl_rsp_i(mon_rsp));

  // MstWidth=2 -> 4 source IDs, so up to 4 messages may be in flight; the slave answers out of order.
  typedef tl_rand_master #(.cfg(Cfg), .Level(UH), .TA(TA), .TT(TT), .MaxOutstanding(4)) master_t;
  typedef tl_rand_slave  #(.cfg(Cfg), .TA(TA), .TT(TT), .MaxOutstanding(4), .OutOfOrder(1)) slave_t;
  typedef tl_a_beat #(.cfg(Cfg)) a_beat_t;

  master_t    mst;
  slave_t     slv;
  tl_testcase tc;

  localparam int unsigned NTxn = 200;

  initial begin
    automatic a_beat_t bad;
    automatic int unsigned n_after_pos;

    tc  = new("tb_tl_driver");
    mst = new(bus);
    slv = new(bus);
    mst.reset();
    slv.reset();
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    fork
      slv.run();  // serve responses forever
    join_none

    // ---- positive: legal random traffic, checker must stay silent ----
    mst.run(NTxn);
    repeat (10) @(posedge clk);
    tc.check(i_chk.n_violations == 0,
             $sformatf("%0d legal random TL-UH messages -> checker silent", NTxn),
             $sformatf("%0d violations", i_chk.n_violations));
    n_after_pos = i_chk.n_violations;

    // ---- negative: one illegal beat must travel driver -> interface -> checker ----
    bad         = new;
    bad.opcode  = Get;
    bad.size    = 3'd2;             // 4-byte access...
    bad.source  = 2'd1;
    bad.address = 32'h0000_0042;    // ...at a non-4-aligned address -> a_addr_aligned must fire
    bad.mask    = 4'b1100;          // natural mask for off=2, so only alignment is wrong
    mst.send_directed(bad);
    repeat (10) @(posedge clk);
    tc.check(i_chk.n_violations > n_after_pos,
             "misaligned Get (addr 0x42, size 2) -> a_addr_aligned fires");

    tc.finish();
  end

  // Safety timeout — always a failure, never a silent pass.
  initial begin
    #500us;
    tc.abort("timeout");
  end
endmodule
