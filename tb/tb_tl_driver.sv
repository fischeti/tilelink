// Phase 2 testbench for the `tl_test` DV layer.
//   * A `tl_rand_master` issues legal random A messages (TL-UH: single beats + bursts, atomics,
//     hints) with up to 4 outstanding, and drains their responses; a `tl_rand_slave` answers with
//     protocol-correct D — out of order — and random ready back-pressure. Both talk through the
//     TB-only `TileLink` interface via a class `tl_driver` — the AXI-style virtual-interface idiom.
//     The bound checker's in-flight-source tracker validates that the concurrent, reordered traffic
//     stays protocol-legal.
//   * The struct-ported `tl_assert` checker is bound onto the same bus by bridging the interface to
//     `req_t`/`rsp_t` with the `TL_ASSIGN_TO_*` macros from assign.svh. On legal traffic it stays
//     silent; the `+NEGALIGN` phase drives one misaligned Get to prove the whole path still fires.
// Run via tb/run_tl_driver.sh.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

module tb_tl_driver;
  import tl_pkg::*;
  import tl_test::*;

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

  tl_assert #(.cfg(Cfg), .Level(UH)) i_chk (
    .clk_i(clk), .rst_ni(rst_n), .tl_req_i(mon_req), .tl_rsp_i(mon_rsp));

  // MstWidth=2 -> 4 source IDs, so up to 4 messages may be in flight; the slave answers out of order.
  typedef tl_rand_master #(.cfg(Cfg), .Level(UH), .TA(TA), .TT(TT), .MaxOutstanding(4)) master_t;
  typedef tl_rand_slave  #(.cfg(Cfg), .TA(TA), .TT(TT), .MaxOutstanding(4), .OutOfOrder(1)) slave_t;
  typedef tl_a_beat #(.cfg(Cfg)) a_beat_t;

  master_t mst;
  slave_t  slv;

  initial begin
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

    // ---- positive phase: legal random traffic, checker must stay silent ----
    mst.run(200);
    $display("TB_TL_DRIVER: positive random phase done (200 msgs), no violations expected");

    // ---- negative phase (plusarg): one illegal beat, checker must fire ----
    if ($test$plusargs("NEGALIGN")) begin
      automatic a_beat_t bad = new;
      bad.opcode  = Get;
      bad.size    = 3'd2;             // 4-byte access...
      bad.source  = 2'd1;
      bad.address = 32'h0000_0042;    // ...at a non-4-aligned address -> a_addr_aligned must fire
      bad.mask    = 4'b1100;          // natural mask for off=2, so only alignment is wrong
      $display("TB_TL_DRIVER: NEGALIGN - injecting misaligned Get (addr 0x42, size 2)");
      mst.send_directed(bad);
    end

    repeat (10) @(posedge clk);
    $display("TB_TL_DRIVER: done");
    $finish;
  end

  // Safety timeout.
  initial begin
    #500us;
    $display("TB_TL_DRIVER: TIMEOUT");
    $finish;
  end
endmodule
