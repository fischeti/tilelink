// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink data width converter: a `tl_downsizer` to a narrower bus, a `tl_upsizer` to a wider one,
// wires for the same width. The manager port's config is
// `tl_pkg::tl_width_conv_cfg(Cfg, MstDataWidth)`.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"

module tl_width_conv #(
  parameter  tl_pkg::tl_cfg_t Cfg          = tl_pkg::TlDefaultCfg,
  /// Width of the manager port's data bus in bytes. A power of two.
  parameter  int unsigned     MstDataWidth = 8,
  localparam tl_pkg::tl_cfg_t MstCfg       = tl_pkg::tl_width_conv_cfg(Cfg, MstDataWidth),
  localparam type             slv_req_t    = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t    = `TL_RSP_T(Cfg),
  localparam type             mst_req_t    = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t    = `TL_RSP_T(MstCfg)
) (
  input  logic     clk_i,
  input  logic     rst_ni,
  /// Subordinate port, facing the master.
  input  slv_req_t slv_req_i,
  output slv_rsp_t slv_rsp_o,
  /// Manager port, facing the slave, `MstDataWidth` bytes wide.
  output mst_req_t mst_req_o,
  input  mst_rsp_t mst_rsp_i
);
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  if (MstDataWidth < Cfg.DataWidth) begin : gen_down
    tl_downsizer #(
      .Cfg         (Cfg),
      .MstDataWidth(MstDataWidth)
    ) i_downsizer (
      .clk_i    (clk_i),
      .rst_ni   (rst_ni),
      .slv_req_i(slv_req_i),
      .slv_rsp_o(slv_rsp_o),
      .mst_req_o(mst_req_o),
      .mst_rsp_i(mst_rsp_i)
    );
  end else begin : gen_up
    // Wires for the same width.
    tl_upsizer #(
      .Cfg         (Cfg),
      .MstDataWidth(MstDataWidth)
    ) i_upsizer (
      .clk_i    (clk_i),
      .rst_ni   (rst_ni),
      .slv_req_i(slv_req_i),
      .slv_rsp_o(slv_rsp_o),
      .mst_req_o(mst_req_o),
      .mst_rsp_i(mst_rsp_i)
    );
  end

endmodule
