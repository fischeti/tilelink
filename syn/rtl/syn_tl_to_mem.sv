// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

`include "tilelink/typedef.svh"

module syn_tl_to_mem #(
  parameter  int unsigned DataWidth      = 8,
  parameter  int unsigned MaxSize        = 6,
  parameter  bit          Atomics        = 1'b1,
  parameter  bit          Hints          = 1'b1,
  parameter  int unsigned MstWidth       = 4,
  parameter  int unsigned MaxOutstanding = 2,
  localparam tl_pkg::tl_cfg_t Cfg    = tl_pkg::tl_uh_cfg(
      .data_width(DataWidth), .max_size(MaxSize), .mst_width(MstWidth), .atomics(Atomics),
      .hints(Hints)
  ),
  localparam type             req_t  = `TL_REQ_T(Cfg),
  localparam type             rsp_t  = `TL_RSP_T(Cfg),
  localparam type             addr_t = `TL_ADDR_T(Cfg),
  localparam type             data_t = `TL_DATA_T(Cfg),
  localparam type             mask_t = `TL_MASK_T(Cfg)
) (
  input  logic  clk_i,
  input  logic  rst_ni,
  input  req_t  slv_req_i,
  output rsp_t  slv_rsp_o,
  output logic  mem_req_o,
  input  logic  mem_gnt_i,
  output addr_t mem_addr_o,
  output logic  mem_we_o,
  output data_t mem_wdata_o,
  output mask_t mem_be_o,
  input  logic  mem_rvalid_i,
  input  data_t mem_rdata_i
);
  tl_to_mem #(
    .Cfg           (Cfg),
    .MaxOutstanding(MaxOutstanding)
  ) i_dut (
    .clk_i,
    .rst_ni,
    .slv_req_i,
    .slv_rsp_o,
    .mem_req_o,
    .mem_gnt_i,
    .mem_addr_o,
    .mem_we_o,
    .mem_wdata_o,
    .mem_be_o,
    .mem_rvalid_i,
    .mem_rdata_i
  );
endmodule
