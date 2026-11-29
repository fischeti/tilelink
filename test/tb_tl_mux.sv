// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `tl_mux` with four ports in front of one out-of-order `tl_sim_mem`, on TL-UH and TL-UL
// links.
//   * Each port has a random master (4 in flight) with its own 256-byte window and its own
//     scoreboard: data correct, every response back on the right port with the original source.
//   * Bursts (TL-UH) from several ports compete for A: they must not interleave (checker on the manager
//     port), and no beat is lost or duplicated.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_mux;
  import tl_pkg::*;
  import tl_test_pkg::*;

  // TL-UL links: single beats only.
  (* astli_sweep = "UL, UH" *)
  parameter tl_level_e Level = UH;

  localparam int unsigned NumPorts = 4;
  localparam tl_cfg_t     Cfg      = (Level == UL) ? tl_ul_cfg(.data_width(4), .mst_width(2)) :
                                     tl_uh_cfg(.data_width(4), .max_size(7), .mst_width(2));
  localparam tl_cfg_t     MstCfg   = tl_mux_cfg(Cfg, NumPorts);
  `TL_TYPEDEF_ALL(tl, Cfg)
  `TL_TYPEDEF_ALL(mst, MstCfg)

  localparam time         TA   = 2ns; // drive delay
  localparam time         TT   = 8ns; // sample delay
  localparam int unsigned NTxn = 500; // requests per port
  localparam int unsigned Win  = 256; // bytes per port

  logic clk, rst_n;
  // 10 ns clock; a run that hangs fails after 1000000 cycles.
  chl_tb_clk_rst #(
    .ResetCycles(4),
    .MaxCycles  (1000000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  // ------------------------------------------------------------------------------------------------
  // DUT and slave
  // ------------------------------------------------------------------------------------------------

  tl_req_t [NumPorts-1:0] up_req;
  tl_rsp_t [NumPorts-1:0] up_rsp;
  mst_req_t dn_req;
  mst_rsp_t dn_rsp;

  tl_mux #(
    .Cfg     (Cfg),
    .NumPorts(NumPorts)
  ) i_dut (
    .clk_i     (clk),
    .rst_ni    (rst_n),
    .slv_reqs_i(up_req),
    .slv_rsps_o(up_rsp),
    .mst_req_o (dn_req),
    .mst_rsp_i (dn_rsp)
  );

  tl_sim_mem #(
    .Cfg           (MstCfg),
    .MaxOutstanding(4 * NumPorts),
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
    .Cfg  (MstCfg),
    .Fatal(1'b0)
  ) i_chk_dn (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(dn_req),
    .tl_rsp_i(dn_rsp)
  );

  // ------------------------------------------------------------------------------------------------
  // One master, monitor and scoreboard per port
  // ------------------------------------------------------------------------------------------------

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) scoreboard_t;

  // Results per port, written when the port is done.
  bit          done[NumPorts];
  int unsigned up_viol[NumPorts];
  int unsigned sb_msgs[NumPorts];
  int unsigned sb_errors[NumPorts];
  int unsigned sb_pending[NumPorts];
  int unsigned sb_reordered[NumPorts];

  for (genvar i = 0; i < NumPorts; i++) begin : gen_port
    tl_if #(
      .Cfg(Cfg)
    ) bus (
      .clk_i(clk)
    );

    tl_req_t req;
    tl_rsp_t rsp;
    `TL_ASSIGN_TO_REQ(req, bus)
    `TL_ASSIGN_FROM_RESP(bus, rsp)
    assign up_req[i] = req;
    assign rsp       = up_rsp[i];

    tl_assert #(
      .Cfg  (Cfg),
      .Fatal(1'b0)
    ) i_chk (
      .clk_i   (clk),
      .rst_ni  (rst_n),
      .tl_req_i(req),
      .tl_rsp_i(rsp)
    );
    assign up_viol[i] = i_chk.n_violations;

    // No two requests in flight overlap, so the scoreboard can predict every read.
    typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                             .AddrSpaceBytes(Win), .AddrBase(i * Win), .MaxOutstanding(4),
                             .NoAddrOverlap(1'b1), .MaxDStall(2)) master_t;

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
      @(posedge rst_n);
      @(posedge clk);

      mon.monitor();
      fork
        sb.run();
      join_none
      ;
      mst.run(NTxn); // returns after the last response
      repeat (20) @(posedge clk);

      sb_msgs[i]      = sb.n_msgs;
      sb_errors[i]    = sb.n_errors;
      sb_pending[i]   = sb.n_pending();
      sb_reordered[i] = sb.n_reordered;
      done[i]         = 1'b1;
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Counters
  // ------------------------------------------------------------------------------------------------

  // Beats on both sides, and cycles where several ports want A.
  int unsigned up_a_beats, up_d_beats, dn_a_beats, dn_d_beats, n_a_contend;
  initial forever @(posedge clk) begin
    if (rst_n) begin
      automatic int unsigned n_a = 0, n_d = 0, n_req = 0;
      for (int unsigned i = 0; i < NumPorts; i++) begin
        n_a   += int'(up_req[i].a_valid && up_rsp[i].a_ready);
        n_d   += int'(up_rsp[i].d_valid && up_req[i].d_ready);
        n_req += int'(up_req[i].a_valid);
      end
      up_a_beats <= up_a_beats + n_a;
      up_d_beats <= up_d_beats + n_d;
      if (n_req > 1) n_a_contend <= n_a_contend + 1;
      if (dn_req.a_valid && dn_rsp.a_ready) dn_a_beats <= dn_a_beats + 1;
      if (dn_rsp.d_valid && dn_req.d_ready) dn_d_beats <= dn_d_beats + 1;
    end
  end

  function automatic int unsigned sum(input int unsigned v[NumPorts]);
    int unsigned s = 0;
    foreach (v[i]) s += v[i];
    return s;
  endfunction

  initial begin
    wait (rst_n);

    foreach (done[i]) wait (done[i]);

    assert ((sum(sb_errors) == 0) && (sum(sb_msgs) == NumPorts * NTxn) && (sum(sb_pending) == 0))
      else $error("%0d ports x %0d memory ops: %0d/%0d/%0d/%0d messages checked, %0d errors",
                  NumPorts, NTxn, sb_msgs[0], sb_msgs[1], sb_msgs[2], sb_msgs[3], sum(sb_errors));
    assert (sum(sb_reordered) > 0)
      else $error("responses come back out of order: %0d reordered", sum(sb_reordered));
    assert ((sum(up_viol) == 0) && (i_chk_dn.n_violations == 0))
      else $error("checkers silent on all ports: %0d/%0d/%0d/%0d up, %0d down", up_viol[0],
                  up_viol[1], up_viol[2], up_viol[3], i_chk_dn.n_violations);
    assert ((up_a_beats == dn_a_beats) && (up_d_beats == dn_d_beats))
      else $error("beats lost or duplicated: A %0d/%0d, D %0d/%0d up/down", up_a_beats, dn_a_beats,
                  up_d_beats, dn_d_beats);
    assert (n_a_contend > 0)
      else $error("several ports request at once -> A arbitrated: %0d cycles", n_a_contend);

    $finish;
  end
endmodule
