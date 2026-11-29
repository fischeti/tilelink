// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink clock-domain crossing: a `chl_cdc_fifo` of `Depth` beats per channel, A from the
// `slv_` domain to the `mst_` domain, D back. The clocks may run at any rate and phase.
//
// `Depth` must be a power of two, at least 2. A pointer step takes about `SyncStages + 1` cycles
// of the other clock to be seen, so a channel streams without gaps only if `Depth` covers that
// round trip. Reset both domains together.
//
// Beats pass through unchanged and in order. The `slv_` port faces the master, the `mst_` port
// faces the slave.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"

module tl_cdc #(
  parameter  tl_pkg::tl_cfg_t Cfg        = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     Depth      = 4,
  parameter  int unsigned     SyncStages = 2,
  localparam type             req_t      = `TL_REQ_T(Cfg),
  localparam type             rsp_t      = `TL_RSP_T(Cfg),
  localparam type             chan_a_t   = `TL_CHAN_A_T(Cfg),
  localparam type             chan_d_t   = `TL_CHAN_D_T(Cfg)
) (
  /// Subordinate port, facing the master, in the `slv_clk_i` domain.
  input  logic slv_clk_i,
  input  logic slv_rst_ni,
  input  req_t slv_req_i,
  output rsp_t slv_rsp_o,
  /// Manager port, facing the slave, in the `mst_clk_i` domain.
  input  logic mst_clk_i,
  input  logic mst_rst_ni,
  output req_t mst_req_o,
  input  rsp_t mst_rsp_i
);
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  chl_cdc_fifo #(
    .data_t    (chan_a_t),
    .Depth     (Depth),
    .SyncStages(SyncStages)
  ) i_cdc_a (
    .src_clk_i  (slv_clk_i),
    .src_rst_ni (slv_rst_ni),
    .src_valid_i(slv_req_i.a_valid),
    .src_ready_o(slv_rsp_o.a_ready),
    .src_data_i (slv_req_i.a),
    .src_count_o(),
    .dst_clk_i  (mst_clk_i),
    .dst_rst_ni (mst_rst_ni),
    .dst_valid_o(mst_req_o.a_valid),
    .dst_ready_i(mst_rsp_i.a_ready),
    .dst_data_o (mst_req_o.a),
    .dst_count_o()
  );

  chl_cdc_fifo #(
    .data_t    (chan_d_t),
    .Depth     (Depth),
    .SyncStages(SyncStages)
  ) i_cdc_d (
    .src_clk_i  (mst_clk_i),
    .src_rst_ni (mst_rst_ni),
    .src_valid_i(mst_rsp_i.d_valid),
    .src_ready_o(mst_req_o.d_ready),
    .src_data_i (mst_rsp_i.d),
    .src_count_o(),
    .dst_clk_i  (slv_clk_i),
    .dst_rst_ni (slv_rst_ni),
    .dst_valid_o(slv_rsp_o.d_valid),
    .dst_ready_i(slv_req_i.d_ready),
    .dst_data_o (slv_rsp_o.d),
    .dst_count_o()
  );

endmodule
