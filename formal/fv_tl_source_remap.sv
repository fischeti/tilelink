// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_source_remap`, for `just formal`: one remapper under every master and slave
// that keep to the protocol, which `tl_assert` assumes on both links, while it checks the
// remapper's side of each. Only IDs below `NumIds` are used, so at most `NumIds` requests are in
// flight. Every D beat goes back to the source whose request took its ID, by a table of its own
// filled from the manager port's first A beats; a response on a free ID goes to the A beat on
// offer. Beats are otherwise the same on both ports, and A passes exactly while an ID is free or a
// burst goes on. The covers show every ID taken while A waits, a response in the cycle of its
// request, a burst acked before its last beat, and an ID taken again.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module fv_tl_source_remap #(
  parameter  int unsigned NumIds    = 2,
  parameter  bit          Bursts    = 1'b1,
  parameter  int unsigned MstWidth  = 2,
  parameter  int unsigned DataWidth = 2,
  localparam tl_pkg::tl_cfg_t Cfg       = tl_fv_pkg::fv_cfg(Bursts, MstWidth, DataWidth),
  localparam tl_pkg::tl_cfg_t MstCfg    = tl_pkg::tl_source_remap_cfg(Cfg, NumIds),
  localparam type             slv_req_t = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type             mst_req_t = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t = `TL_RSP_T(MstCfg)
) (
  input logic     clk_i,
  input logic     rst_ni,
  input slv_req_t slv_req_i,
  input mst_rsp_t mst_rsp_i
);
  localparam int unsigned NumIdVals = 2 ** MstCfg.MstWidth;

  typedef `TL_SOURCE_T(Cfg) source_t;
  typedef `TL_SOURCE_T(MstCfg) id_t;

  slv_rsp_t slv_rsp;
  mst_req_t mst_req;

  tl_source_remap #(
    .Cfg   (Cfg),
    .NumIds(NumIds)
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
    .Cfg      (MstCfg),
    .AssumeSlv(1'b1)
  ) i_chk_mst (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .tl_req_i(mst_req),
    .tl_rsp_i(mst_rsp_i)
  );

  // The source of each ID's request, from the manager port's first A beats.
  source_t [NumIdVals-1:0] src_d, src_q;
  always_comb begin
    src_d = src_q;
    if (i_chk_mst.a_new) src_d[mst_req.a.source] = slv_req_i.a.source;
  end
  `CHL_FF(src_q, src_d, '0)

  // IDs in flight, by the manager port's checker; a burst on A keeps its ID.
  logic id_free, a_burst;
  always_comb begin
    id_free = 1'b0;
    for (int unsigned i = 0; i < NumIds; i++) id_free |= !i_chk_mst.track_q[i].valid;
  end
  assign a_burst = (i_chk_slv.a_left_q != '0);

  id_t     d_id;
  source_t d_src;
  assign d_id  = mst_rsp_i.d.source;
  assign d_src = i_chk_mst.track_q[d_id].valid ? src_q[d_id] : slv_req_i.a.source;

  `CHL_ASSERT(id_range, !mst_req.a_valid || (int'(mst_req.a.source) < NumIds),
              "an ID at or above NumIds")
  `CHL_ASSERT(d_source, !slv_rsp.d_valid || (slv_rsp.d.source == d_src),
              "a D beat does not go back to the source of its request")
  `CHL_ASSERT(
      a_through,
      (mst_req.a.opcode == slv_req_i.a.opcode) && (mst_req.a.param == slv_req_i.a.param) &&
          (mst_req.a.size == slv_req_i.a.size) &&
          (mst_req.a.address == slv_req_i.a.address) &&
          (mst_req.a.mask == slv_req_i.a.mask) && (mst_req.a.data == slv_req_i.a.data) &&
          (mst_req.a.corrupt == slv_req_i.a.corrupt), "an A field other than the source is not passed through"
  )
  `CHL_ASSERT(
      d_through,
      (slv_rsp.d.opcode == mst_rsp_i.d.opcode) && (slv_rsp.d.param == mst_rsp_i.d.param) &&
          (slv_rsp.d.size == mst_rsp_i.d.size) && (slv_rsp.d.sink == mst_rsp_i.d.sink) &&
          (slv_rsp.d.denied == mst_rsp_i.d.denied) &&
          (slv_rsp.d.data == mst_rsp_i.d.data) &&
          (slv_rsp.d.corrupt == mst_rsp_i.d.corrupt) &&
          (slv_rsp.d_valid == mst_rsp_i.d_valid) && (mst_req.d_ready == slv_req_i.d_ready), "a D field other than the source is not passed through"
  )
  `CHL_ASSERT(
      a_go, (mst_req.a_valid == (slv_req_i.a_valid && (a_burst || id_free))) &&
                (slv_rsp.a_ready == (mst_rsp_i.a_ready && (a_burst || id_free))), "A does not pass exactly while an ID is free or a burst goes on"
  )

  // An ID taken again after its response.
  logic taken_q;
  id_t  taken_id_q;
  always_ff @(posedge clk_i) begin
    taken_q    <= i_chk_mst.d_done;
    taken_id_q <= i_chk_mst.d_done_src;
  end

  `CHL_COVER(all_taken, !id_free && slv_req_i.a_valid && !a_burst)
  `CHL_COVER(same_cycle, i_chk_mst.a_new && i_chk_mst.d_done &&
                         (mst_rsp_i.d.source == mst_req.a.source))
  `CHL_COVER(retake, taken_q && i_chk_mst.a_new && (mst_req.a.source == taken_id_q))
  if (Bursts) begin : gen_burst_covers
    `CHL_COVER(early_ack, a_burst && i_chk_mst.d_done &&
                          (i_chk_mst.d_done_src == i_chk_mst.a_fbeat_q.source))
  end
endmodule
