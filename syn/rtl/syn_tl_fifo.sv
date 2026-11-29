// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

`include "tilelink/typedef.svh"

module syn_tl_fifo #(
  parameter  int unsigned DataWidth = 8,
  parameter  int unsigned MaxSize   = 6,
  parameter  bit          Atomics   = 1'b1,
  parameter  bit          Hints     = 1'b1,
  parameter  int unsigned MstWidth  = 4,
  parameter  int unsigned ADepth    = 2,
  parameter  int unsigned DDepth    = 2,
  localparam tl_pkg::tl_cfg_t Cfg   = tl_pkg::tl_uh_cfg(
      .data_width(DataWidth), .max_size(MaxSize), .mst_width(MstWidth), .atomics(Atomics),
      .hints(Hints)
  ),
  localparam type             req_t = `TL_REQ_T(Cfg),
  localparam type             rsp_t = `TL_RSP_T(Cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  req_t slv_req_i,
  output rsp_t slv_rsp_o,
  output req_t mst_req_o,
  input  rsp_t mst_rsp_i
);
  tl_fifo #(
    .Cfg   (Cfg),
    .ADepth(ADepth),
    .DDepth(DDepth)
  ) i_dut (
    .clk_i,
    .rst_ni,
    .slv_req_i,
    .slv_rsp_o,
    .mst_req_o,
    .mst_rsp_i
  );
endmodule
