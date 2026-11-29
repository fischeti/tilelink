// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

`include "tilelink/typedef.svh"

// A path through several modules: `tl_xbar`, then on manager port 0 a `tl_fragmenter` and a
// `tl_to_mem`. The other manager ports are outputs.
module syn_tl_chain #(
  parameter  int unsigned DataWidth   = 8,
  parameter  int unsigned MaxSize     = 6,
  parameter  bit          Atomics     = 1'b1,
  parameter  bit          Hints       = 1'b1,
  parameter  int unsigned MstWidth    = 4,
  parameter  int unsigned NumSlvPorts = 4,
  parameter  int unsigned NumMstPorts = 4,
  parameter  int unsigned MstMaxSize  = 3,
  localparam tl_pkg::tl_cfg_t Cfg       = tl_pkg::tl_uh_cfg(
      .data_width(DataWidth), .max_size(MaxSize), .mst_width(MstWidth), .atomics(Atomics),
      .hints(Hints)
  ),
  localparam tl_pkg::tl_cfg_t XbarCfg   = tl_pkg::tl_mux_cfg(Cfg, NumSlvPorts),
  localparam tl_pkg::tl_cfg_t MemCfg    = tl_pkg::tl_fragmenter_cfg(XbarCfg, MstMaxSize),
  localparam type             slv_req_t = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type             mst_req_t = `TL_REQ_T(XbarCfg),
  localparam type             mst_rsp_t = `TL_RSP_T(XbarCfg),
  localparam type             mem_req_t = `TL_REQ_T(MemCfg),
  localparam type             mem_rsp_t = `TL_RSP_T(MemCfg),
  localparam type             addr_t    = `TL_ADDR_T(MemCfg),
  localparam type             data_t    = `TL_DATA_T(MemCfg),
  localparam type             mask_t    = `TL_MASK_T(MemCfg),
  localparam type             mst_idx_t = logic [chl_pkg::idx_width(NumMstPorts)-1:0]
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  slv_req_t [NumSlvPorts-1:0] slv_reqs_i,
  output slv_rsp_t [NumSlvPorts-1:0] slv_rsps_o,
  output mst_req_t [NumMstPorts-1:1] mst_reqs_o,
  input  mst_rsp_t [NumMstPorts-1:1] mst_rsps_i,
  input  logic [NumSlvPorts-1:0]     en_default_mst_port_i,
  input  mst_idx_t [NumSlvPorts-1:0] default_mst_port_i,
  output logic  mem_req_o,
  input  logic  mem_gnt_i,
  output addr_t mem_addr_o,
  output logic  mem_we_o,
  output data_t mem_wdata_o,
  output mask_t mem_be_o,
  input  logic  mem_rvalid_i,
  input  data_t mem_rdata_i
);
  typedef logic [NumMstPorts-1:0][Cfg.AddrWidth-1:0] addrs_t;
  typedef mst_idx_t [NumMstPorts-1:0] ports_t;

  function automatic addrs_t rule_addrs(int unsigned offset);
    for (int unsigned r = 0; r < NumMstPorts; r++) rule_addrs[r] = (r << 24) + offset;
  endfunction

  function automatic ports_t rule_ports();
    for (int unsigned r = 0; r < NumMstPorts; r++) rule_ports[r] = mst_idx_t'(r);
  endfunction

  mst_req_t [NumMstPorts-1:0] xbar_reqs;
  mst_rsp_t [NumMstPorts-1:0] xbar_rsps;
  mem_req_t mem_req;
  mem_rsp_t mem_rsp;

  tl_xbar #(
    .Cfg          (Cfg),
    .NumSlvPorts  (NumSlvPorts),
    .NumMstPorts  (NumMstPorts),
    .NumRules     (NumMstPorts),
    .RuleFirstAddr(rule_addrs(0)),
    .RuleLastAddr (rule_addrs((1 << 24) - 1)),
    .RuleMstPort  (rule_ports())
  ) i_xbar (
    .clk_i,
    .rst_ni,
    .slv_reqs_i,
    .slv_rsps_o,
    .mst_reqs_o(xbar_reqs),
    .mst_rsps_i(xbar_rsps),
    .en_default_mst_port_i,
    .default_mst_port_i
  );

  assign mst_reqs_o = xbar_reqs[NumMstPorts-1:1];
  assign xbar_rsps[NumMstPorts-1:1] = mst_rsps_i;

  tl_fragmenter #(
    .Cfg    (XbarCfg),
    .MaxSize(MstMaxSize)
  ) i_fragmenter (
    .clk_i,
    .rst_ni,
    .slv_req_i(xbar_reqs[0]),
    .slv_rsp_o(xbar_rsps[0]),
    .mst_req_o(mem_req),
    .mst_rsp_i(mem_rsp)
  );

  tl_to_mem #(
    .Cfg(MemCfg)
  ) i_to_mem (
    .clk_i,
    .rst_ni,
    .slv_req_i(mem_req),
    .slv_rsp_o(mem_rsp),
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
