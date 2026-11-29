// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

`include "tilelink/typedef.svh"

module syn_tl_cdc #(
  parameter  int unsigned DataWidth = 8,
  parameter  int unsigned MaxSize   = 6,
  parameter  bit          Atomics   = 1'b1,
  parameter  bit          Hints     = 1'b1,
  parameter  int unsigned MstWidth  = 4,
  parameter  int unsigned Depth     = 4,
  localparam tl_pkg::tl_cfg_t Cfg   = tl_pkg::tl_uh_cfg(
      .data_width(DataWidth), .max_size(MaxSize), .mst_width(MstWidth), .atomics(Atomics),
      .hints(Hints)
  ),
  localparam type             req_t = `TL_REQ_T(Cfg),
  localparam type             rsp_t = `TL_RSP_T(Cfg)
) (
  input  logic slv_clk_i,
  input  logic slv_rst_ni,
  input  req_t slv_req_i,
  output rsp_t slv_rsp_o,
  input  logic mst_clk_i,
  input  logic mst_rst_ni,
  output req_t mst_req_o,
  input  rsp_t mst_rsp_i
);
  tl_cdc #(
    .Cfg  (Cfg),
    .Depth(Depth)
  ) i_dut (
    .slv_clk_i,
    .slv_rst_ni,
    .slv_req_i,
    .slv_rsp_o,
    .mst_clk_i,
    .mst_rst_ni,
    .mst_req_o,
    .mst_rsp_i
  );
endmodule
