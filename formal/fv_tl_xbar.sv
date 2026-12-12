// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_xbar`, for `just formal`: one crossbar under every set of masters and
// slaves that keep to the protocol, which `tl_assert` assumes on every link, while it checks the
// crossbar's side of each.
//
// The address space has four regions of 16 bytes: region `r < 3` maps to manager port
// `r % NumMstPorts`, region 3 to none. Default ports are free, held after reset.
// An A beat is taken on a manager port only in the cycle its subordinate port's is, unchanged but
// for the port index in the upper source bits, and only on the port its address maps to, or the
// default port for an unmapped one. One that maps to a port is taken there. Each D beat taken on a
// manager port is taken in the same cycle on the subordinate port in its upper source bits,
// unchanged but for them. Any other D beat a subordinate port takes is denied, by its error slave.
// The covers show each subordinate port reaching each manager port, an unmapped request denied
// and one sent to the default port, and two subordinate ports competing for one manager port.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module fv_tl_xbar #(
  parameter  bit          Bursts      = 1'b1,
  parameter  int unsigned NumSlvPorts = 2,
  parameter  int unsigned NumMstPorts = 2,
  parameter  int unsigned MstWidth    = 1,
  parameter  int unsigned DataWidth   = 2,
  localparam tl_pkg::tl_cfg_t Cfg       = tl_fv_pkg::fv_cfg(Bursts, MstWidth, DataWidth),
  localparam tl_pkg::tl_cfg_t MstCfg    = tl_pkg::tl_mux_cfg(Cfg, NumSlvPorts),
  localparam int unsigned     NumRules  = 3,
  localparam type             mst_idx_t = logic [chl_pkg::idx_width(NumMstPorts)-1:0],
  localparam type             slv_req_t = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type             mst_req_t = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t = `TL_RSP_T(MstCfg)
) (
  input logic clk_i,
  input logic rst_ni,
  input slv_req_t [NumSlvPorts-1:0] slv_reqs_i,
  input mst_rsp_t [NumMstPorts-1:0] mst_rsps_i,
  input logic [NumSlvPorts-1:0]     en_default_mst_port_i,
  input mst_idx_t [NumSlvPorts-1:0] default_mst_port_i
);
  localparam int unsigned PortW = $clog2(NumSlvPorts);
  localparam int unsigned Err   = NumMstPorts; // the error slave, as a route

  typedef logic [Cfg.AddrWidth-1:0] addr_t;
  typedef logic [(PortW>0 ? PortW : 1)-1:0] port_t;
  typedef logic [$clog2(NumMstPorts+1)-1:0] route_t;

  function automatic logic [NumRules-1:0][Cfg.AddrWidth-1:0] first_addr();
    for (int unsigned r = 0; r < NumRules; r++) first_addr[r] = addr_t'(16 * r);
  endfunction
  function automatic logic [NumRules-1:0][Cfg.AddrWidth-1:0] last_addr();
    for (int unsigned r = 0; r < NumRules; r++) last_addr[r] = addr_t'(16 * r + 15);
  endfunction
  function automatic mst_idx_t [NumRules-1:0] rule_port();
    for (int unsigned r = 0; r < NumRules; r++) rule_port[r] = mst_idx_t'(r % NumMstPorts);
  endfunction

  slv_rsp_t [NumSlvPorts-1:0] slv_rsps;
  mst_req_t [NumMstPorts-1:0] mst_reqs;

  tl_xbar #(
    .Cfg          (Cfg),
    .NumSlvPorts  (NumSlvPorts),
    .NumMstPorts  (NumMstPorts),
    .NumRules     (NumRules),
    .RuleFirstAddr(first_addr()),
    .RuleLastAddr (last_addr()),
    .RuleMstPort  (rule_port())
  ) i_dut (
    .clk_i                (clk_i),
    .rst_ni               (rst_ni),
    .slv_reqs_i           (slv_reqs_i),
    .slv_rsps_o           (slv_rsps),
    .mst_reqs_o           (mst_reqs),
    .mst_rsps_i           (mst_rsps_i),
    .en_default_mst_port_i(en_default_mst_port_i),
    .default_mst_port_i   (default_mst_port_i)
  );

  `CHL_ASSUME_RESET_FIRST()

  for (genvar i = 0; i < NumSlvPorts; i++) begin : gen_chk_slv
    tl_assert #(
      .Cfg      (Cfg),
      .AssumeMst(1'b1)
    ) i_chk (
      .clk_i   (clk_i),
      .rst_ni  (rst_ni),
      .tl_req_i(slv_reqs_i[i]),
      .tl_rsp_i(slv_rsps[i])
    );
  end

  for (genvar j = 0; j < NumMstPorts; j++) begin : gen_chk_mst
    tl_assert #(
      .Cfg      (MstCfg),
      .AssumeSlv(1'b1)
    ) i_chk (
      .clk_i   (clk_i),
      .rst_ni  (rst_ni),
      .tl_req_i(mst_reqs[j]),
      .tl_rsp_i(mst_rsps_i[j])
    );
  end

  // The default ports name manager ports and hold after reset.
  logic [NumSlvPorts-1:0]     en_default_q;
  mst_idx_t [NumSlvPorts-1:0] default_q;
  always_ff @(posedge clk_i) begin
    en_default_q <= en_default_mst_port_i;
    default_q    <= default_mst_port_i;
  end
  `CHL_ASSUME(
      default_held, !rst_ni || ((en_default_mst_port_i == en_default_q) &&
                                (default_mst_port_i == default_q)), "the default ports changed"
  )
  for (genvar i = 0; i < NumSlvPorts; i++) begin : gen_default
    `CHL_ASSUME(default_port, default_mst_port_i[i] < NumMstPorts, "a default port names no port")
  end

  /// Where an A beat at `address` goes, from a port with the given default.
  function automatic route_t route(
    input addr_t    address,
    input logic     en_default,
    input mst_idx_t dflt
  );
    int unsigned region = int'(address) / 16;
    if (region < NumRules) return route_t'(region % NumMstPorts);
    if (en_default) return route_t'(dflt);
    return route_t'(Err);
  endfunction

  logic [NumSlvPorts-1:0]   slv_a_hs, slv_d_hs, d_from_mst;
  logic [NumMstPorts-1:0]   mst_a_hs, mst_d_hs;
  port_t [NumMstPorts-1:0]  a_port, d_port;
  route_t [NumSlvPorts-1:0] a_route;

  for (genvar i = 0; i < NumSlvPorts; i++) begin : gen_slv_hs
    assign slv_a_hs[i] = slv_reqs_i[i].a_valid && slv_rsps[i].a_ready;
    assign slv_d_hs[i] = slv_rsps[i].d_valid && slv_reqs_i[i].d_ready;
    assign a_route[i]  = route(slv_reqs_i[i].a.address, en_default_mst_port_i[i],
                               default_mst_port_i[i]);
  end
  for (genvar j = 0; j < NumMstPorts; j++) begin : gen_mst_hs
    assign mst_a_hs[j] = mst_reqs[j].a_valid && mst_rsps_i[j].a_ready;
    assign mst_d_hs[j] = mst_rsps_i[j].d_valid && mst_reqs[j].d_ready;
    assign a_port[j]   = (PortW > 0) ? port_t'(mst_reqs[j].a.source >> Cfg.MstWidth) : '0;
    assign d_port[j]   = (PortW > 0) ? port_t'(mst_rsps_i[j].d.source >> Cfg.MstWidth) : '0;
  end
  always_comb begin
    d_from_mst = '0;
    for (int unsigned j = 0; j < NumMstPorts; j++) if (mst_d_hs[j]) d_from_mst[d_port[j]] = 1'b1;
  end

  // ------------------------------------------------------------------------------------------------
  // Manager ports
  // ------------------------------------------------------------------------------------------------

  for (genvar j = 0; j < NumMstPorts; j++) begin : gen_mst
    slv_req_t a_slv;
    slv_rsp_t d_slv;
    assign a_slv = slv_reqs_i[a_port[j]];
    assign d_slv = slv_rsps[d_port[j]];

    `CHL_ASSERT(
        a_taken, !mst_a_hs[j] ||
                 ((a_port[j] < NumSlvPorts) && slv_a_hs[a_port[j]] &&
                  (a_route[a_port[j]] == j)), "an A beat is taken on a manager port it does not map to, or not from its port"
    )
    `CHL_ASSERT(
        a_beat, !mst_a_hs[j] ||
                ((mst_reqs[j].a.opcode == a_slv.a.opcode) &&
                 (mst_reqs[j].a.param == a_slv.a.param) &&
                 (mst_reqs[j].a.size == a_slv.a.size) &&
                 (mst_reqs[j].a.source[Cfg.MstWidth-1:0] == a_slv.a.source) &&
                 (mst_reqs[j].a.address == a_slv.a.address) &&
                 (mst_reqs[j].a.mask == a_slv.a.mask) &&
                 (mst_reqs[j].a.data == a_slv.a.data) &&
                 (mst_reqs[j].a.corrupt == a_slv.a.corrupt)), "an A beat changes on its way through the crossbar"
    )
    `CHL_ASSERT(d_taken, !mst_d_hs[j] || ((d_port[j] < NumSlvPorts) && slv_d_hs[d_port[j]]),
                "a D beat is taken on a manager port, but not on its subordinate port")
    `CHL_ASSERT(
        d_beat, !mst_d_hs[j] ||
                ((d_slv.d.opcode == mst_rsps_i[j].d.opcode) &&
                 (d_slv.d.param == mst_rsps_i[j].d.param) &&
                 (d_slv.d.size == mst_rsps_i[j].d.size) &&
                 (d_slv.d.source == mst_rsps_i[j].d.source[Cfg.MstWidth-1:0]) &&
                 (d_slv.d.sink == mst_rsps_i[j].d.sink) &&
                 (d_slv.d.denied == mst_rsps_i[j].d.denied) &&
                 (d_slv.d.data == mst_rsps_i[j].d.data) &&
                 (d_slv.d.corrupt == mst_rsps_i[j].d.corrupt)), "a D beat changes on its way through the crossbar"
    )
  end

  // ------------------------------------------------------------------------------------------------
  // Subordinate ports
  // ------------------------------------------------------------------------------------------------

  for (genvar i = 0; i < NumSlvPorts; i++) begin : gen_slv
    `CHL_ASSERT(
        a_routed, !(slv_a_hs[i] && (a_route[i] != Err)) ||
                  (mst_a_hs[a_route[i]] && (a_port[a_route[i]] == i)), "an A beat is not taken on the manager port it maps to"
    )
    `CHL_ASSERT(d_denied, !(slv_d_hs[i] && !d_from_mst[i]) || slv_rsps[i].d.denied,
                "a D beat that comes from no manager port is not denied")

    `CHL_COVER(denied, slv_d_hs[i] && !d_from_mst[i])
    `CHL_COVER(default, slv_a_hs[i] && (int'(slv_reqs_i[i].a.address) / 16 >= NumRules) &&
                        (a_route[i] != Err))
    for (genvar j = 0; j < NumMstPorts; j++) begin : gen_route
      `CHL_COVER(route, mst_a_hs[j] && (a_port[j] == i))
    end
  end

  if (NumSlvPorts > 1) begin : gen_compete
    `CHL_COVER(compete, slv_reqs_i[0].a_valid && slv_reqs_i[1].a_valid &&
                        (a_route[0] == a_route[1]) && (a_route[0] != Err))
  end
endmodule
