// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink isolation, e.g. in front of a slave that is reset or powered down.
//
// When `isolate_i` rises, new requests wait and those in flight finish; then `isolated_o` rises.
// While isolated, the manager port's outputs are zero and its inputs are ignored. New requests wait,
// or with `Terminate` a `tl_err_slv` denies them. When `isolate_i` falls, the denied requests in
// flight finish; then `isolated_o` falls. `isolated_o` changes only with nothing in flight, so a
// message never spans both. It is high in reset and falls in the first cycle without `isolate_i`.
//
// The module adds no latency. `isolate_i` must be synchronous to `clk_i`.

`include "tilelink/typedef.svh"
`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_isolate #(
  parameter  tl_pkg::tl_cfg_t Cfg = tl_pkg::TlDefaultCfg,
  /// While isolated, deny requests instead of holding them.
  parameter  bit  Terminate = 1'b0,
  localparam type req_t     = `TL_REQ_T(Cfg),
  localparam type rsp_t     = `TL_RSP_T(Cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  /// Subordinate port, facing the master.
  input  req_t slv_req_i,
  output rsp_t slv_rsp_o,
  /// Manager port, facing the slave.
  output req_t mst_req_o,
  input  rsp_t mst_rsp_i,
  /// Isolate the manager port.
  input  logic isolate_i,
  /// The manager port is isolated: nothing in flight on it, its outputs zero.
  output logic isolated_o
);
  import tl_pkg::*;
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  // Messages in flight up to their first D beat: at most one per source.
  typedef logic [Cfg.MstWidth:0] cnt_t;

  logic isolated_d, isolated_q;
  logic a_open, a_hs, d_hs, a_busy, d_busy, idle;
  cnt_t cnt_d, cnt_q;
  req_t req;     // `slv_req_i`, without new messages while a change is pending
  rsp_t rsp;     // response of the side in use
  rsp_t err_rsp; // response of the error slave, zero without one

  // A new message starts only with no change pending; a burst always completes.
  assign a_open = a_busy || (isolate_i == isolated_q);

  always_comb begin
    req         = slv_req_i;
    req.a_valid = slv_req_i.a_valid && a_open;
  end

  assign mst_req_o = isolated_q ? req_t'('0) : req;
  assign rsp       = isolated_q ? err_rsp : mst_rsp_i;

  always_comb begin
    slv_rsp_o         = rsp;
    slv_rsp_o.a_ready = rsp.a_ready && a_open;
  end

  if (Terminate) begin : gen_terminate
    req_t err_req;
    assign err_req = isolated_q ? req : req_t'('0);

    tl_err_slv #(
      .Cfg(Cfg)
    ) i_err_slv (
      .clk_i    (clk_i),
      .rst_ni   (rst_ni),
      .slv_req_i(err_req),
      .slv_rsp_o(err_rsp)
    );
  end else begin : gen_hold
    assign err_rsp = '0;
  end

  // ------------------------------------------------------------------------------------------------
  // Messages in flight
  // ------------------------------------------------------------------------------------------------

  assign a_hs = slv_req_i.a_valid && slv_rsp_o.a_ready;
  assign d_hs = slv_rsp_o.d_valid && slv_req_i.d_ready;

  tl_burst_lock #(
    .Cfg  (Cfg),
    .sel_t(logic)
  ) i_a_lock (
    .clk_i     (clk_i),
    .rst_ni    (rst_ni),
    .hs_i      (a_hs),
    .has_data_i(a_opcode_has_data(slv_req_i.a.opcode)),
    .size_i    (slv_req_i.a.size),
    .sel_i     (1'b0),
    .busy_o    (a_busy),
    .sel_o     ()
  );

  tl_burst_lock #(
    .Cfg  (Cfg),
    .sel_t(logic)
  ) i_d_lock (
    .clk_i     (clk_i),
    .rst_ni    (rst_ni),
    .hs_i      (d_hs),
    .has_data_i(d_opcode_has_data(slv_rsp_o.d.opcode)),
    .size_i    (slv_rsp_o.d.size),
    .sel_i     (1'b0),
    .busy_o    (d_busy),
    .sel_o     ()
  );

  // A message counts from its first A beat to its first D beat, which may come in the same cycle
  // (spec §4.2). The bursts on either channel are tracked apart, since a slave may answer a Put
  // burst before its last beat.
  assign cnt_d = cnt_q + cnt_t'(a_hs && !a_busy) - cnt_t'(d_hs && !d_busy);
  assign idle  = (cnt_q == '0) && !a_busy && !d_busy;

  // `isolated_q` follows `isolate_i` while nothing is in flight.
  assign isolated_d = idle ? isolate_i : isolated_q;
  assign isolated_o = isolated_q;

  `CHL_FF(cnt_q, cnt_d, '0)
  `CHL_FF(isolated_q, isolated_d, 1'b1)

endmodule
