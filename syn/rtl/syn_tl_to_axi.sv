// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

`include "tilelink/typedef.svh"
`include "tilelink/axi_typedef.svh"

module syn_tl_to_axi #(
  parameter  int unsigned DataWidth  = 8,
  parameter  int unsigned MaxSize    = 6,
  parameter  bit          Atomics    = 1'b1,
  parameter  bit          Hints      = 1'b1,
  parameter  int unsigned MstWidth   = 4,
  // The largest atomic, log2 bytes: at most 8 bytes on AXI.
  parameter  int          AtomicSize = 3,
  localparam tl_pkg::tl_cfg_t      Cfg    = tl_pkg::tl_uh_cfg(
      .data_width(DataWidth), .max_size(MaxSize), .mst_width(MstWidth), .atomics(Atomics),
      .hints(Hints), .atomic_size(AtomicSize)
  ),
  localparam tl_axi_pkg::axi_cfg_t MstCfg = tl_axi_pkg::tl_to_axi_cfg(Cfg),
  localparam type slv_req_t = `TL_REQ_T(Cfg),
  localparam type slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type mst_req_t = `TL_AXI_REQ_T(MstCfg),
  localparam type mst_rsp_t = `TL_AXI_RSP_T(MstCfg)
) (
  input  logic     clk_i,
  input  logic     rst_ni,
  input  slv_req_t slv_req_i,
  output slv_rsp_t slv_rsp_o,
  output mst_req_t mst_req_o,
  input  mst_rsp_t mst_rsp_i
);
  tl_to_axi #(
    .Cfg(Cfg)
  ) i_dut (
    .clk_i,
    .rst_ni,
    .slv_req_i,
    .slv_rsp_o,
    .mst_req_o,
    .mst_rsp_i
  );
endmodule
