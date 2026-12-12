// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

`include "tilelink/typedef.svh"
`include "tilelink/axi_typedef.svh"

module syn_tl_from_axi #(
  parameter  int unsigned DataWidth  = 8,
  parameter  int unsigned IdWidth    = 4,
  parameter  int unsigned MaxSize    = 6,
  parameter  int unsigned NumTags    = 4,
  parameter  int unsigned RdBufBeats = 16,
  parameter  int unsigned NumWrTxn   = 4,
  parameter  bit          Atomics    = 1'b1,
  localparam tl_axi_pkg::axi_cfg_t Cfg = tl_axi_pkg::axi_cfg(
      .data_width(DataWidth), .id_width(IdWidth)
  ),
  localparam tl_pkg::tl_cfg_t MstCfg = tl_axi_pkg::tl_from_axi_cfg(Cfg, MaxSize, NumTags, Atomics),
  localparam type slv_req_t = `TL_AXI_REQ_T(Cfg),
  localparam type slv_rsp_t = `TL_AXI_RSP_T(Cfg),
  localparam type mst_req_t = `TL_REQ_T(MstCfg),
  localparam type mst_rsp_t = `TL_RSP_T(MstCfg)
) (
  input  logic     clk_i,
  input  logic     rst_ni,
  input  slv_req_t slv_req_i,
  output slv_rsp_t slv_rsp_o,
  output mst_req_t mst_req_o,
  input  mst_rsp_t mst_rsp_i
);
  tl_from_axi #(
    .Cfg       (Cfg),
    .MaxSize   (MaxSize),
    .NumTags   (NumTags),
    .RdBufBeats(RdBufBeats),
    .NumWrTxn  (NumWrTxn),
    .Atomics   (Atomics)
  ) i_dut (
    .clk_i,
    .rst_ni,
    .slv_req_i,
    .slv_rsp_o,
    .mst_req_o,
    .mst_rsp_i
  );
endmodule
