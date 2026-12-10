// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_err_slv`, for `just formal`: one error slave under every master that keeps
// to the protocol, which `tl_assert` assumes, while it checks the slave's responses. Every D beat is
// denied and carries zero data. Taking a request's A beats one at a time, the slave answers it as
// soon as the last is in and takes A only while it is not answering, so `d_valid` is high exactly
// while a request is fully in and not yet answered, by the checker's count of beats. The covers show
// a denied burst on D, a Put burst answered, and two requests back to back.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"

module fv_tl_err_slv #(
  parameter  bit          Bursts    = 1'b1,
  parameter  int unsigned MstWidth  = 2,
  parameter  int unsigned DataWidth = 2,
  localparam tl_pkg::tl_cfg_t Cfg   = tl_fv_pkg::fv_cfg(Bursts, MstWidth, DataWidth),
  localparam type             req_t = `TL_REQ_T(Cfg),
  localparam type             rsp_t = `TL_RSP_T(Cfg)
) (
  input logic clk_i,
  input logic rst_ni,
  input req_t slv_req_i
);
  rsp_t slv_rsp;

  tl_err_slv #(
    .Cfg(Cfg)
  ) i_dut (
    .clk_i    (clk_i),
    .rst_ni   (rst_ni),
    .slv_req_i(slv_req_i),
    .slv_rsp_o(slv_rsp)
  );

  `CHL_ASSUME_RESET_FIRST()

  tl_assert #(
    .Cfg      (Cfg),
    .AssumeMst(1'b1)
  ) i_chk (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .tl_req_i(slv_req_i),
    .tl_rsp_i(slv_rsp)
  );

  // A request is outstanding at the checker: from its first A beat until its last D beat.
  logic outstanding, answering;
  always_comb begin
    outstanding = 1'b0;
    for (int unsigned i = 0; i < 2 ** Cfg.MstWidth; i++) outstanding |= i_chk.track_q[i].valid;
  end
  assign answering = outstanding && (i_chk.a_left_q == '0);

  `CHL_ASSERT(denied, !slv_rsp.d_valid || slv_rsp.d.denied, "a D beat is not denied")
  `CHL_ASSERT(data_zero, !slv_rsp.d_valid || (slv_rsp.d.data == '0), "a D beat carries data")
  `CHL_ASSERT(d_valid, slv_rsp.d_valid == answering,
              "d_valid is not high exactly while a request is in and not answered")
  `CHL_ASSERT(a_ready, slv_rsp.a_ready == !slv_rsp.d_valid,
              "a_ready is not high exactly while the slave is not answering")

  // A request comes in the cycle after the last one was answered.
  logic d_done_q;
  always_ff @(posedge clk_i) d_done_q <= i_chk.d_done;
  `CHL_COVER(back_to_back, d_done_q && slv_req_i.a_valid && slv_rsp.a_ready)
  if (Bursts) begin : gen_burst_covers
    `CHL_COVER(d_burst, i_chk.d_done && (slv_rsp.d.opcode == tl_pkg::AccessAckData) &&
                        (int'(slv_rsp.d.size) == Cfg.MaxSize))
    `CHL_COVER(put_burst, i_chk.d_done && (slv_rsp.d.opcode == tl_pkg::AccessAck) &&
                          (int'(slv_rsp.d.size) == Cfg.MaxSize))
  end
endmodule
