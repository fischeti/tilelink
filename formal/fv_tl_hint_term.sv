// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_hint_term`, for `just formal`: one hint terminator under every master and
// slave that keep to the protocol, which `tl_assert` assumes on both links, while it checks the
// terminator's side of each. The manager port's checker has no hints, so no Intent reaches the
// slave.
//
// Other A beats pass through unchanged. An Intent is taken exactly while no HintAck is waiting. Its
// HintAck, with the Intent's size and source, goes out once the slave's D is not inside a burst,
// and holds the slave's D meanwhile; otherwise D passes through unchanged. The covers show a
// HintAck waiting for a D burst, an Intent waiting for a HintAck, and a request passing while a
// HintAck waits.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module fv_tl_hint_term #(
  parameter  bit          Bursts    = 1'b1,
  parameter  int unsigned MstWidth  = 2,
  parameter  int unsigned DataWidth = 2,
  localparam tl_pkg::tl_cfg_t Cfg    = tl_fv_pkg::fv_cfg(Bursts, MstWidth, DataWidth),
  localparam tl_pkg::tl_cfg_t MstCfg = tl_pkg::tl_hint_term_cfg(Cfg),
  localparam type             req_t  = `TL_REQ_T(Cfg),
  localparam type             rsp_t  = `TL_RSP_T(Cfg)
) (
  input logic clk_i,
  input logic rst_ni,
  input req_t slv_req_i,
  input rsp_t mst_rsp_i
);
  import tl_pkg::*;

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)

  rsp_t slv_rsp;
  req_t mst_req;

  tl_hint_term #(
    .Cfg(Cfg)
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

  // The Intent waiting for its HintAck, from its A beat until the HintAck is taken.
  logic    intent, take, ack, ack_hs, pend_d, pend_q, d_burst;
  size_t   size_q;
  source_t src_q;

  assign intent  = Cfg.Hints && (slv_req_i.a.opcode == Intent);
  assign take    = i_chk_slv.a_new && intent;
  assign d_burst = (i_chk_mst.d_left_q != '0);
  assign ack     = pend_q && !d_burst;
  assign ack_hs  = ack && slv_req_i.d_ready;
  assign pend_d  = take || (pend_q && !ack_hs);

  `CHL_FF(pend_q, pend_d, 1'b0)
  `CHL_FFL(size_q, slv_req_i.a.size, take, '0)
  `CHL_FFL(src_q, slv_req_i.a.source, take, '0)

  `CHL_ASSERT(
      a_other, intent ||
               ((mst_req.a == slv_req_i.a) && (mst_req.a_valid == slv_req_i.a_valid) &&
                (slv_rsp.a_ready == mst_rsp_i.a_ready)), "an A beat other than an Intent is not passed through"
  )
  `CHL_ASSERT(a_intent, !intent || (!mst_req.a_valid && (slv_rsp.a_ready == !pend_q)),
              "an Intent reaches the slave, or is not taken exactly while no HintAck waits")
  `CHL_ASSERT(
      d_ack, !ack ||
             (slv_rsp.d_valid && !mst_req.d_ready && (slv_rsp.d.opcode == HintAck) &&
              (slv_rsp.d.param == '0) && (slv_rsp.d.size == size_q) &&
              (slv_rsp.d.source == src_q) && !slv_rsp.d.denied && !slv_rsp.d.corrupt), "a waiting HintAck does not go out between the slave's D messages"
  )
  `CHL_ASSERT(
      d_other, ack ||
               ((slv_rsp.d == mst_rsp_i.d) && (slv_rsp.d_valid == mst_rsp_i.d_valid) &&
                (mst_req.d_ready == slv_req_i.d_ready)), "a D beat of the slave is not passed through"
  )

  `CHL_COVER(ack, ack_hs)
  `CHL_COVER(ack_waits, pend_q && d_burst && mst_rsp_i.d_valid)
  `CHL_COVER(intent_waits, pend_q && slv_req_i.a_valid && intent && (i_chk_slv.a_left_q == '0))
  `CHL_COVER(other_passes, pend_q && i_chk_mst.a_new)
endmodule
