// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_isolate`, for `just formal`: one isolation under every master that keeps to
// the protocol, every `isolate_i`, and every slave that keeps to it while not isolated and drives
// anything while isolated, which the manager port's `tl_assert` does not see then.
//
// It is isolated in reset and out of it. `isolated_o` changes only to the `isolate_i` of the cycle
// before, only with nothing in flight on the subordinate port, and always then. While isolated,
// nothing is in flight on the manager port and its outputs are zero; without `Terminate` the
// subordinate port takes and sends nothing; with it every request is taken and answered at once,
// denied, and no new one taken while answering or once `isolate_i` fell. While a change is
// pending, no new message starts on either port. Otherwise both ports are the same wires. The
// covers show an isolation, its end, an `isolate_i` dropped before it, a wait for messages in
// flight, a burst acked before its last beat while waiting, a request held or denied while
// isolated.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"

module fv_tl_isolate #(
  parameter  bit          Terminate = 1'b0,
  parameter  bit          Bursts    = 1'b1,
  parameter  int unsigned MstWidth  = 2,
  parameter  int unsigned DataWidth = 2,
  localparam tl_pkg::tl_cfg_t Cfg   = tl_fv_pkg::fv_cfg(Bursts, MstWidth, DataWidth),
  localparam type             req_t = `TL_REQ_T(Cfg),
  localparam type             rsp_t = `TL_RSP_T(Cfg)
) (
  input logic clk_i,
  input logic rst_ni,
  input req_t slv_req_i,
  input rsp_t mst_rsp_i,
  input logic isolate_i
);
  rsp_t slv_rsp, mst_rsp_seen;
  req_t mst_req;
  logic isolated;

  tl_isolate #(
    .Cfg      (Cfg),
    .Terminate(Terminate)
  ) i_dut (
    .clk_i     (clk_i),
    .rst_ni    (rst_ni),
    .slv_req_i (slv_req_i),
    .slv_rsp_o (slv_rsp),
    .mst_req_o (mst_req),
    .mst_rsp_i (mst_rsp_i),
    .isolate_i (isolate_i),
    .isolated_o(isolated)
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

  // While isolated, the manager port is no link: the slave may drive anything.
  assign mst_rsp_seen = isolated ? rsp_t'('0) : mst_rsp_i;

  tl_assert #(
    .Cfg      (Cfg),
    .AssumeSlv(1'b1)
  ) i_chk_mst (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .tl_req_i(mst_req),
    .tl_rsp_i(mst_rsp_seen)
  );

  // Nothing in flight on a port, by its checker: no request without its last D beat, no A burst.
  logic slv_idle, mst_idle;
  always_comb begin
    slv_idle = (i_chk_slv.a_left_q == '0);
    mst_idle = (i_chk_mst.a_left_q == '0);
    for (int unsigned i = 0; i < 2 ** Cfg.MstWidth; i++) begin
      slv_idle &= !i_chk_slv.track_q[i].valid;
      mst_idle &= !i_chk_mst.track_q[i].valid;
    end
  end

  logic rst_q, isolate_q, isolated_q, slv_idle_q;
  always_ff @(posedge clk_i) begin
    rst_q      <= rst_ni;
    isolate_q  <= isolate_i;
    isolated_q <= isolated;
    slv_idle_q <= slv_idle;
  end

  logic pending, changed;
  assign pending = (isolate_i != isolated);
  assign changed = (isolated != isolated_q);

  `CHL_ASSERT(reset, rst_q || isolated, "not isolated in or right out of reset", clk_i, 1'b1)
  `CHL_ASSERT(follows, !changed || (isolated == isolate_q),
              "isolated_o changed, but not to the isolate_i of the cycle before")
  `CHL_ASSERT(idle_only, !changed || slv_idle_q,
              "isolated_o changed with a message in flight on the subordinate port")
  // In reset, `isolate_i` is ignored.
  `CHL_ASSERT(idle_always, !(rst_q && slv_idle_q) || (isolated == isolate_q),
              "isolated_o did not follow isolate_i with nothing in flight")

  `CHL_ASSERT(mst_zero, !isolated || (mst_req == '0),
              "manager port outputs not zero while isolated")
  `CHL_ASSERT(mst_idle, !isolated || mst_idle,
              "isolated with a message in flight on the manager port")
  if (Terminate) begin : gen_terminate
    `CHL_ASSERT(denied, !(isolated && slv_rsp.d_valid) || slv_rsp.d.denied,
                "a response while isolated is not denied")
    // While isolated, the error slave answers a request once it is in, and takes the next after.
    `CHL_ASSERT(answers,
                !isolated || (slv_rsp.d_valid == (!slv_idle && (i_chk_slv.a_left_q == '0))),
                "while isolated, d_valid is not high exactly while a request is in and unanswered")
    `CHL_ASSERT(takes, !(isolated && !pending) || (slv_rsp.a_ready == !slv_rsp.d_valid),
                "while isolated, a_ready is not high exactly while not answering")
  end else begin : gen_hold
    `CHL_ASSERT(held, !isolated || (!slv_rsp.a_ready && !slv_rsp.d_valid),
                "the subordinate port takes or answers a request while isolated")
  end

  // A burst always completes; a new message waits for the change.
  `CHL_ASSERT(pending_held,
              !(pending && (i_chk_slv.a_left_q == '0)) || (!slv_rsp.a_ready && !mst_req.a_valid),
              "a new message starts while a change is pending")
  `CHL_ASSERT(mst_new, !i_chk_mst.a_new || (!isolate_i && !isolated),
              "a new message on the manager port while isolate_i or isolated_o is high")
  `CHL_ASSERT(through_req,
              isolated || (pending && (i_chk_slv.a_left_q == '0)) || (mst_req == slv_req_i),
              "the manager port does not pass the request through")
  `CHL_ASSERT(through_rsp,
              isolated || (pending && (i_chk_slv.a_left_q == '0)) || (slv_rsp == mst_rsp_i),
              "the subordinate port does not pass the response through")
  `CHL_ASSERT(
      through_pending, isolated || !pending ||
                           ((mst_req.a == slv_req_i.a) &&
                            (mst_req.d_ready == slv_req_i.d_ready) &&
                            (slv_rsp.d == mst_rsp_i.d) &&
                            (slv_rsp.d_valid == mst_rsp_i.d_valid)), "a beat is not passed through while a change is pending"
  )

  `CHL_COVER(isolation, changed && isolated)
  `CHL_COVER(release, changed && !isolated)
  `CHL_COVER(abort, isolate_q && !isolate_i && !isolated && !changed && !slv_idle_q)
  `CHL_COVER(drain, pending && !isolated && !mst_idle)
  `CHL_COVER(held, isolated && slv_req_i.a_valid && !slv_rsp.a_ready)
  if (Bursts) begin : gen_burst_covers
    `CHL_COVER(early_ack, pending && !isolated && (i_chk_slv.a_left_q != '0) &&
                          !i_chk_slv.track_q[i_chk_slv.a_fbeat_q.source].valid)
  end
  if (Terminate) begin : gen_terminate_covers
    `CHL_COVER(denied, isolated && slv_rsp.d_valid && slv_req_i.d_ready)
  end
endmodule
