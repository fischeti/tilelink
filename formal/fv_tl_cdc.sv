// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_cdc`, for `just formal` with `multiclock on`: one crossing under every
// master and slave that keep to the protocol, which `tl_assert` assumes in each one's domain, while
// it checks the crossing's side of each. The two clocks are free, so the proof covers every ratio
// and phase; one reset resets both domains together.
//
// On each channel, beats leave unchanged and in order, none that did not come in, valid only with
// one to send, and no more than `Depth` held. The covers show each channel full and a burst on
// each.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"

module fv_tl_cdc #(
  parameter  bit          Bursts     = 1'b1,
  parameter  int unsigned Depth      = 2,
  parameter  int unsigned SyncStages = 2,
  parameter  int unsigned MstWidth   = 1,
  parameter  int unsigned DataWidth  = 2,
  parameter  bit          Protocol   = 1'b1,
  localparam tl_pkg::tl_cfg_t Cfg      = tl_fv_pkg::fv_cfg(Bursts, MstWidth, DataWidth),
  localparam type             req_t    = `TL_REQ_T(Cfg),
  localparam type             rsp_t    = `TL_RSP_T(Cfg),
  localparam type             chan_a_t = `TL_CHAN_A_T(Cfg),
  localparam type             chan_d_t = `TL_CHAN_D_T(Cfg)
) (
  input logic slv_clk_i,
  input logic mst_clk_i,
  input logic rst_ni,
  input req_t slv_req_i,
  input rsp_t mst_rsp_i,
  /// The A and D beats to follow, held.
  input logic [tl_fv_pkg::seq_width(Depth)-1:0] pick_a_i,
  input logic [tl_fv_pkg::seq_width(Depth)-1:0] pick_d_i
);
  rsp_t slv_rsp;
  req_t mst_req;

  tl_cdc #(
    .Cfg       (Cfg),
    .Depth     (Depth),
    .SyncStages(SyncStages)
  ) i_dut (
    .slv_clk_i (slv_clk_i),
    .slv_rst_ni(rst_ni),
    .slv_req_i (slv_req_i),
    .slv_rsp_o (slv_rsp),
    .mst_clk_i (mst_clk_i),
    .mst_rst_ni(rst_ni),
    .mst_req_o (mst_req),
    .mst_rsp_i (mst_rsp_i)
  );

  if (1) begin : gen_reset_slv
    `CHL_ASSUME_RESET_FIRST(slv_clk_i, rst_ni)
  end
  if (1) begin : gen_reset_mst
    `CHL_ASSUME_RESET_FIRST(mst_clk_i, rst_ni)
  end

  // The protocol on both ports, or none: the channels need none.
  if (Protocol) begin : gen_protocol
    tl_assert #(
      .Cfg      (Cfg),
      .AssumeMst(1'b1)
    ) i_chk_slv (
      .clk_i   (slv_clk_i),
      .rst_ni  (rst_ni),
      .tl_req_i(slv_req_i),
      .tl_rsp_i(slv_rsp)
    );

    tl_assert #(
      .Cfg      (Cfg),
      .AssumeSlv(1'b1)
    ) i_chk_mst (
      .clk_i   (mst_clk_i),
      .rst_ni  (rst_ni),
      .tl_req_i(mst_req),
      .tl_rsp_i(mst_rsp_i)
    );
  end

  tl_fv_cdc_order #(
    .beat_t  (chan_a_t),
    .Capacity(Depth)
  ) i_order_a (
    .rst_ni     (rst_ni),
    .pick_i     (pick_a_i),
    .in_clk_i   (slv_clk_i),
    .in_valid_i (slv_req_i.a_valid),
    .in_ready_i (slv_rsp.a_ready),
    .in_beat_i  (slv_req_i.a),
    .out_clk_i  (mst_clk_i),
    .out_valid_i(mst_req.a_valid),
    .out_ready_i(mst_rsp_i.a_ready),
    .out_beat_i (mst_req.a)
  );

  tl_fv_cdc_order #(
    .beat_t  (chan_d_t),
    .Capacity(Depth)
  ) i_order_d (
    .rst_ni     (rst_ni),
    .pick_i     (pick_d_i),
    .in_clk_i   (mst_clk_i),
    .in_valid_i (mst_rsp_i.d_valid),
    .in_ready_i (mst_req.d_ready),
    .in_beat_i  (mst_rsp_i.d),
    .out_clk_i  (slv_clk_i),
    .out_valid_i(slv_rsp.d_valid),
    .out_ready_i(slv_req_i.d_ready),
    .out_beat_i (slv_rsp.d)
  );

  // The last beat of a burst leaves on each channel.
  if (Protocol && Bursts) begin : gen_burst_covers
    `CHL_COVER(a_burst,
               mst_req.a_valid && mst_rsp_i.a_ready && (gen_protocol.i_chk_mst.a_left_q == 'd1),
               mst_clk_i)
    `CHL_COVER(d_burst,
               slv_rsp.d_valid && slv_req_i.d_ready && (gen_protocol.i_chk_slv.d_left_q == 'd1),
               slv_clk_i)
  end
endmodule
