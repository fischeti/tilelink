// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

`include "tilelink/typedef.svh"

// One rule per manager port, a 16 MiB window each from address 0.
module syn_tl_xbar #(
  parameter  int unsigned DataWidth   = 8,
  parameter  int unsigned MaxSize     = 6,
  parameter  bit          Atomics     = 1'b1,
  parameter  bit          Hints       = 1'b1,
  parameter  int unsigned MstWidth    = 4,
  parameter  int unsigned NumSlvPorts = 4,
  parameter  int unsigned NumMstPorts = 4,
  localparam tl_pkg::tl_cfg_t Cfg       = tl_pkg::tl_uh_cfg(
      .data_width(DataWidth), .max_size(MaxSize), .mst_width(MstWidth), .atomics(Atomics),
      .hints(Hints)
  ),
  localparam tl_pkg::tl_cfg_t MstCfg    = tl_pkg::tl_mux_cfg(Cfg, NumSlvPorts),
  localparam type             slv_req_t = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type             mst_req_t = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t = `TL_RSP_T(MstCfg),
  localparam type             mst_idx_t = logic [chl_pkg::idx_width(NumMstPorts)-1:0]
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  slv_req_t [NumSlvPorts-1:0] slv_reqs_i,
  output slv_rsp_t [NumSlvPorts-1:0] slv_rsps_o,
  output mst_req_t [NumMstPorts-1:0] mst_reqs_o,
  input  mst_rsp_t [NumMstPorts-1:0] mst_rsps_i,
  input  logic [NumSlvPorts-1:0]     en_default_mst_port_i,
  input  mst_idx_t [NumSlvPorts-1:0] default_mst_port_i
);
  typedef logic [NumMstPorts-1:0][Cfg.AddrWidth-1:0] addrs_t;
  typedef mst_idx_t [NumMstPorts-1:0] ports_t;

  function automatic addrs_t rule_addrs(int unsigned offset);
    for (int unsigned r = 0; r < NumMstPorts; r++) rule_addrs[r] = (r << 24) + offset;
  endfunction

  function automatic ports_t rule_ports();
    for (int unsigned r = 0; r < NumMstPorts; r++) rule_ports[r] = mst_idx_t'(r);
  endfunction

  tl_xbar #(
    .Cfg          (Cfg),
    .NumSlvPorts  (NumSlvPorts),
    .NumMstPorts  (NumMstPorts),
    .NumRules     (NumMstPorts),
    .RuleFirstAddr(rule_addrs(0)),
    .RuleLastAddr (rule_addrs((1 << 24) - 1)),
    .RuleMstPort  (rule_ports())
  ) i_dut (
    .clk_i,
    .rst_ni,
    .slv_reqs_i,
    .slv_rsps_o,
    .mst_reqs_o,
    .mst_rsps_i,
    .en_default_mst_port_i,
    .default_mst_port_i
  );
endmodule
