// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TB-only TileLink interface, with a clock for class-based drivers. Connect it to struct-ported RTL
// with the `TL_ASSIGN_*` macros.
interface tl_if #(
  parameter tl_pkg::tl_cfg_t Cfg = tl_pkg::TlDefaultCfg
) (
  input logic clk_i
);

  tl_pkg::a_opcode_e a_opcode;
  logic [2:0]        a_param;
  logic [Cfg.SizeWidth-1:0]   a_size;
  logic [Cfg.MstWidth-1:0]    a_source;
  logic [Cfg.AddrWidth-1:0]   a_address;
  logic [Cfg.DataWidth-1:0]   a_mask;
  logic [Cfg.DataWidth*8-1:0] a_data;
  logic a_corrupt;
  logic a_valid;
  logic a_ready;

  tl_pkg::d_opcode_e d_opcode;
  logic [1:0]        d_param;
  logic [Cfg.SizeWidth-1:0] d_size;
  logic [Cfg.MstWidth-1:0]  d_source;
  logic [Cfg.SlvWidth-1:0]  d_sink;
  logic d_denied;
  logic [Cfg.DataWidth*8-1:0] d_data;
  logic d_corrupt;
  logic d_valid;
  logic d_ready;

  modport Master (
    output a_opcode,
           a_param,
           a_size,
           a_source,
           a_address,
           a_mask,
           a_data,
           a_corrupt,
           a_valid,
    input  a_ready,
    input  d_opcode,
           d_param,
           d_size,
           d_source,
           d_sink,
           d_denied,
           d_data,
           d_corrupt,
           d_valid,
    output d_ready
  );

  modport Slave (
    input  a_opcode,
           a_param,
           a_size,
           a_source,
           a_address,
           a_mask,
           a_data,
           a_corrupt,
           a_valid,
    output a_ready,
    output d_opcode,
           d_param,
           d_size,
           d_source,
           d_sink,
           d_denied,
           d_data,
           d_corrupt,
           d_valid,
    input  d_ready
  );

  modport Monitor (
    input a_opcode,
          a_param,
          a_size,
          a_source,
          a_address,
          a_mask,
          a_data,
          a_corrupt,
          a_valid,
    input a_ready,
    input d_opcode,
          d_param,
          d_size,
          d_source,
          d_sink,
          d_denied,
          d_data,
          d_corrupt,
          d_valid,
    input d_ready
  );

endinterface
