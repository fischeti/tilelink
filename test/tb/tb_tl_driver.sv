// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for the random master and slave.
//   * Random TL-UH traffic, 4 in flight, answered out of order: `tl_assert` reports nothing.
//   * One misaligned Get: `tl_assert` reports it.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_driver;
  import tl_pkg::*;
  import tl_test_pkg::*;

  localparam tl_cfg_t Cfg = tl_uh_cfg(.data_width(4), .max_size(7), .mst_width(2));
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time TA = 2ns; // drive delay
  localparam time TT = 8ns; // sample delay

  logic clk, rst_n;
  // 10 ns clock; a run that hangs fails after 50000 cycles.
  chl_tb_clk_rst #(
    .ResetCycles(4),
    .MaxCycles  (50000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  tl_if #(
    .Cfg(Cfg)
  ) bus (
    .clk_i(clk)
  );

  // Structs for the checker.
  tl_req_t mon_req;
  tl_rsp_t mon_rsp;
  `TL_ASSIGN_TO_REQ(mon_req, bus)
  `TL_ASSIGN_TO_RESP(mon_rsp, bus)

  // Fatal(0) so the test can count violations.
  tl_assert #(
    .Cfg  (Cfg),
    .Fatal(1'b0)
  ) i_chk (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(mon_req),
    .tl_rsp_i(mon_rsp)
  );

  // MstWidth = 2 gives 4 source IDs, so up to 4 requests in flight.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MaxOutstanding(4)) master_t;
  typedef tl_rand_slave #(.Cfg(Cfg), .TA(TA), .TT(TT), .MaxOutstanding(4), .OutOfOrder(1)) slave_t;
  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;

  master_t mst;
  slave_t  slv;

  localparam int unsigned NTxn = 200;

  initial begin
    automatic a_beat_t     bad;
    automatic int unsigned n_after_pos;

    mst = new(bus);
    slv = new(bus);
    mst.reset();
    slv.reset();
    wait (rst_n);
    @(posedge clk);

    fork
      slv.run();
    join_none

    // ---- legal random traffic ----
    mst.run(NTxn);
    repeat (10) @(posedge clk);
    assert (i_chk.n_violations == 0)
      else $error("%0d legal random TL-UH messages -> checker silent: %0d violations", NTxn,
                  i_chk.n_violations);
    n_after_pos = i_chk.n_violations;

    // ---- misaligned Get ----
    bad         = new;
    bad.opcode  = Get;
    bad.size    = 3'd2;          // 4 bytes
    bad.source  = 2'd1;
    bad.address = 32'h0000_0042; // not 4-byte aligned
    bad.mask    = 4'b1100;       // mask itself is correct
    mst.send_directed(bad);
    repeat (10) @(posedge clk);
    assert (i_chk.n_violations > n_after_pos)
      else $error("misaligned Get (addr 0x42, size 2) -> a_addr_aligned fires");

    $finish;
  end
endmodule
