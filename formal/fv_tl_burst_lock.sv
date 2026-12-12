// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_burst_lock`, for `just formal`: one lock on the A channel and one on the D
// channel of a link on which master and slave keep to the protocol, which `tl_assert` assumes. The
// selects are free.
//
// Each lock is busy exactly while the checker counts a burst in progress on its channel, and then
// holds the select of the burst's first beat. On a link without bursts it is never busy and passes
// the select through. The covers show a burst on each channel held while the select changes.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module fv_tl_burst_lock #(
  parameter  bit          Bursts    = 1'b1,
  parameter  int unsigned DataWidth = 2,
  localparam tl_pkg::tl_cfg_t Cfg   = tl_fv_pkg::fv_cfg(Bursts, 1, DataWidth),
  localparam type             req_t = `TL_REQ_T(Cfg),
  localparam type             rsp_t = `TL_RSP_T(Cfg),
  localparam type             sel_t = logic [1:0]
) (
  input logic clk_i,
  input logic rst_ni,
  input req_t req_i,
  input rsp_t rsp_i,
  input sel_t a_sel_i,
  input sel_t d_sel_i
);
  import tl_pkg::*;

  `CHL_ASSUME_RESET_FIRST()

  tl_assert #(
    .Cfg      (Cfg),
    .AssumeMst(1'b1),
    .AssumeSlv(1'b1)
  ) i_chk (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .tl_req_i(req_i),
    .tl_rsp_i(rsp_i)
  );

  logic a_hs, d_hs, a_busy, d_busy;
  sel_t a_sel, d_sel, a_first_q, d_first_q;

  assign a_hs = req_i.a_valid && rsp_i.a_ready;
  assign d_hs = rsp_i.d_valid && req_i.d_ready;

  tl_burst_lock #(
    .Cfg  (Cfg),
    .sel_t(sel_t)
  ) i_a_lock (
    .clk_i     (clk_i),
    .rst_ni    (rst_ni),
    .hs_i      (a_hs),
    .has_data_i(a_opcode_has_data(req_i.a.opcode)),
    .size_i    (req_i.a.size),
    .sel_i     (a_sel_i),
    .busy_o    (a_busy),
    .sel_o     (a_sel)
  );

  tl_burst_lock #(
    .Cfg  (Cfg),
    .sel_t(sel_t)
  ) i_d_lock (
    .clk_i     (clk_i),
    .rst_ni    (rst_ni),
    .hs_i      (d_hs),
    .has_data_i(d_opcode_has_data(rsp_i.d.opcode)),
    .size_i    (rsp_i.d.size),
    .sel_i     (d_sel_i),
    .busy_o    (d_busy),
    .sel_o     (d_sel)
  );

  // The select of each channel's first beat of a message.
  `CHL_FFL(a_first_q, a_sel_i, i_chk.a_new, '0)
  `CHL_FFL(d_first_q, d_sel_i, i_chk.d_new, '0)

  `CHL_ASSERT(a_busy, a_busy == (i_chk.a_left_q != '0),
              "the A lock is not busy exactly while an A burst is in progress")
  `CHL_ASSERT(d_busy, d_busy == (i_chk.d_left_q != '0),
              "the D lock is not busy exactly while a D burst is in progress")
  `CHL_ASSERT(a_sel, !a_busy || (a_sel == a_first_q),
              "the A lock does not hold the select of the burst's first beat")
  `CHL_ASSERT(d_sel, !d_busy || (d_sel == d_first_q),
              "the D lock does not hold the select of the burst's first beat")

  if (!Bursts) begin : gen_no_bursts
    `CHL_ASSERT(a_wires, a_sel == a_sel_i, "the A lock does not pass the select through")
    `CHL_ASSERT(d_wires, d_sel == d_sel_i, "the D lock does not pass the select through")
  end else begin : gen_covers
    `CHL_COVER(a_held, a_hs && a_busy && (i_chk.a_left_q == 'd1) && (a_sel_i != a_sel))
    `CHL_COVER(d_held, d_hs && d_busy && (i_chk.d_left_q == 'd1) && (d_sel_i != d_sel))
  end
endmodule
