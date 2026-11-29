// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `tl_width_conv` from an 8-byte bus to 2 bytes (downsizer), 8 (wires) and 32 (upsizer),
// on TL-UH with bursts up to 32 bytes and on TL-UL (one point each). A random master (4 in flight) into an out-of-order
// `tl_sim_mem`, with a scoreboard: data correct, checkers silent on both sides, and every message
// the number of beats its size takes on the manager port's bus.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_width_conv;
  import tl_pkg::*;
  import tl_test_pkg::*;

  (* astli_sweep = "2, 8, 32" *)
  parameter int unsigned MstDataWidth = 2;
  (* astli_sweep = "UL, UH" *)
  parameter tl_level_e Level = UH;

  localparam tl_cfg_t Cfg    = (Level == UL) ? tl_ul_cfg(.data_width(8), .mst_width(2)) :
                               tl_uh_cfg(.data_width(8), .mst_width(2), .max_size(5));
  localparam tl_cfg_t MstCfg = tl_width_conv_cfg(Cfg, MstDataWidth);
  `TL_TYPEDEF_ALL(tl, Cfg)
  `TL_TYPEDEF_ALL(mst, MstCfg)

  localparam time         TA   = 2ns; // drive delay
  localparam time         TT   = 8ns; // sample delay
  localparam int unsigned NTxn = 600;

  logic clk, rst_n;
  // 10 ns clock; a run that hangs fails after 1000000 cycles.
  chl_tb_clk_rst #(
    .ResetCycles(4),
    .MaxCycles  (1000000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  tl_if #(
    .Cfg(Cfg)
  ) bus (
    .clk_i(clk)
  );

  tl_req_t  up_req;
  tl_rsp_t  up_rsp;
  mst_req_t dn_req;
  mst_rsp_t dn_rsp;
  `TL_ASSIGN_TO_REQ(up_req, bus)
  `TL_ASSIGN_FROM_RESP(bus, up_rsp)

  tl_width_conv #(
    .Cfg         (Cfg),
    .MstDataWidth(MstDataWidth)
  ) i_dut (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(up_req),
    .slv_rsp_o(up_rsp),
    .mst_req_o(dn_req),
    .mst_rsp_i(dn_rsp)
  );

  tl_sim_mem #(
    .Cfg           (MstCfg),
    .MaxOutstanding(4),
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
    .Fatal(1'b0)
  ) i_chk_up (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(up_req),
    .tl_rsp_i(up_rsp)
  );
  tl_assert #(
    .Cfg  (MstCfg),
    .Fatal(1'b0)
  ) i_chk_dn (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(dn_req),
    .tl_rsp_i(dn_rsp)
  );

  // A beats on the manager port, and those its messages take on a `MstDataWidth`-byte bus.
  int unsigned up_left, dn_a_beats, exp_dn_a_beats;
  initial forever @(posedge clk) begin
    if (rst_n) begin
      if (up_req.a_valid && up_rsp.a_ready) begin
        if (up_left == 0) begin
          automatic logic has_data = a_opcode_has_data(up_req.a.opcode);
          exp_dn_a_beats += tl_num_beats(has_data, int'(up_req.a.size), MstDataWidth);
          up_left = tl_num_beats(has_data, int'(up_req.a.size), Cfg.DataWidth) - 1;
        end else begin
          up_left--;
        end
      end
      if (dn_req.a_valid && dn_rsp.a_ready) dn_a_beats++;
    end
  end

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  // Get and Put, bursts up to 4 beats, no overlap in flight.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MemOpsOnly(1'b1), .AddrSpaceBytes(256),
                           .MaxOutstanding(4), .NoAddrOverlap(1'b1), .MaxDStall(2)) master_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) scoreboard_t;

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
    wait (rst_n);
    @(posedge clk);

    mon.monitor();
    fork
      sb.run();
    join_none
    ;

    mst.run(NTxn); // returns after the last response
    repeat (20) @(posedge clk);

    assert ((sb.n_errors == 0) && (sb.n_msgs == NTxn) && (sb.n_pending() == 0))
      else $error("scoreboard: %0d messages checked, %0d errors", sb.n_msgs, sb.n_errors);
    assert ((i_chk_up.n_violations == 0) && (i_chk_dn.n_violations == 0))
      else $error("checkers: %0d master side, %0d slave side", i_chk_up.n_violations,
                  i_chk_dn.n_violations);
    assert (dn_a_beats == exp_dn_a_beats)
      else $error("%0d A beats on the manager port, want %0d", dn_a_beats, exp_dn_a_beats);

    $finish;
  end
endmodule
