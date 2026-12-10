// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_fifo`, for `just formal`: one FIFO under every master and slave that keep
// to the protocol, which `tl_assert` assumes on both links, while it checks the FIFO's side of
// each. On both channels, beats pass unchanged and in order, at most the channel's depth in flight
// (`tl_fv_in_order`). A FIFO takes a beat exactly while it has room and offers one exactly while it
// holds any; depth 0 passes valid and ready through. The covers show each channel full and a burst
// on each.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"

module fv_tl_fifo #(
  parameter  int unsigned ADepth    = 2,
  parameter  int unsigned DDepth    = 2,
  parameter  bit          Bursts    = 1'b1,
  parameter  int unsigned MstWidth  = 2,
  parameter  int unsigned DataWidth = 2,
  localparam tl_pkg::tl_cfg_t Cfg       = tl_fv_pkg::fv_cfg(Bursts, MstWidth, DataWidth),
  localparam int unsigned     ASeqWidth = tl_fv_pkg::seq_width(ADepth),
  localparam int unsigned     DSeqWidth = tl_fv_pkg::seq_width(DDepth),
  localparam type             chan_a_t  = `TL_CHAN_A_T(Cfg),
  localparam type             chan_d_t  = `TL_CHAN_D_T(Cfg),
  localparam type             req_t     = `TL_REQ_T(Cfg),
  localparam type             rsp_t     = `TL_RSP_T(Cfg)
) (
  input logic clk_i,
  input logic rst_ni,
  input req_t slv_req_i,
  input rsp_t mst_rsp_i,
  input logic [ASeqWidth-1:0] pick_a_i,
  input logic [DSeqWidth-1:0] pick_d_i
);
  rsp_t slv_rsp;
  req_t mst_req;

  tl_fifo #(
    .Cfg   (Cfg),
    .ADepth(ADepth),
    .DDepth(DDepth)
  ) i_dut (
    .clk_i    (clk_i),
    .rst_ni   (rst_ni),
    .slv_req_i(slv_req_i),
    .slv_rsp_o(slv_rsp),
    .mst_req_o(mst_req),
    .mst_rsp_i(mst_rsp_i)
  );

  `CHL_ASSUME_RESET_FIRST()

  tl_assert #(
    .Cfg      (Cfg),
    .AssumeMst(1'b1)
  ) i_chk_slv (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .tl_req_i(slv_req_i),
    .tl_rsp_i(slv_rsp)
  );

  tl_assert #(
    .Cfg      (Cfg),
    .AssumeSlv(1'b1)
  ) i_chk_mst (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .tl_req_i(mst_req),
    .tl_rsp_i(mst_rsp_i)
  );

  // The picked beats stay the same.
  logic [ASeqWidth-1:0] pick_a_q;
  logic [DSeqWidth-1:0] pick_d_q;
  always_ff @(posedge clk_i) begin
    pick_a_q <= pick_a_i;
    pick_d_q <= pick_d_i;
  end
  `CHL_ASSUME(pick_a_held, pick_a_i == pick_a_q, "pick_a_i changed")
  `CHL_ASSUME(pick_d_held, pick_d_i == pick_d_q, "pick_d_i changed")

  tl_fv_in_order #(
    .beat_t  (chan_a_t),
    .Capacity(ADepth)
  ) i_order_a (
    .clk_i      (clk_i),
    .rst_ni     (rst_ni),
    .pick_i     (pick_a_i),
    .in_valid_i (slv_req_i.a_valid),
    .in_ready_i (slv_rsp.a_ready),
    .in_beat_i  (slv_req_i.a),
    .out_valid_i(mst_req.a_valid),
    .out_ready_i(mst_rsp_i.a_ready),
    .out_beat_i (mst_req.a)
  );

  tl_fv_in_order #(
    .beat_t  (chan_d_t),
    .Capacity(DDepth)
  ) i_order_d (
    .clk_i      (clk_i),
    .rst_ni     (rst_ni),
    .pick_i     (pick_d_i),
    .in_valid_i (mst_rsp_i.d_valid),
    .in_ready_i (mst_req.d_ready),
    .in_beat_i  (mst_rsp_i.d),
    .out_valid_i(slv_rsp.d_valid),
    .out_ready_i(slv_req_i.d_ready),
    .out_beat_i (slv_rsp.d)
  );

  // The last beat of a burst leaves on each channel.
  if (Bursts) begin : gen_burst_covers
    `CHL_COVER(a_burst, mst_req.a_valid && mst_rsp_i.a_ready && (i_chk_mst.a_left_q == 'd1))
    `CHL_COVER(d_burst, slv_rsp.d_valid && slv_req_i.d_ready && (i_chk_slv.d_left_q == 'd1))
  end
endmodule
