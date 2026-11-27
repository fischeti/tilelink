// TileLink crossbar: `NumSlvPorts` subordinate ports (masters) to `NumMstPorts` manager ports
// (slaves).
//
// Each subordinate port decodes the A address with a `chl_addr_decode` over the address rules and
// routes the request through a `tl_demux`. An address that matches no rule goes to the port's default manager port if
// `en_default_mst_port_i` is set, else to a private `tl_err_slv`, which denies it. Each manager port
// collects requests from all subordinate ports with a `tl_mux`, which adds the subordinate port
// index to the source: the manager ports' config is `tl_pkg::tl_mux_cfg(Cfg, NumSlvPorts)`.
//
// `NumCuts` puts a `tl_cut` with that many stages on every link between a demux and a mux.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"

module tl_xbar #(
  parameter  tl_pkg::tl_cfg_t Cfg         = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     NumSlvPorts = 2,
  parameter  int unsigned     NumMstPorts = 2,
  parameter  int unsigned     NumRules    = 1,
  parameter  int unsigned     NumCuts     = 0,
  /// Manager port index, as in the address rules.
  localparam type             mst_idx_t   = logic [chl_pkg::idx_width(NumMstPorts)-1:0],
  /// Address rules: rule `r` sends `RuleFirstAddr[r]` to `RuleLastAddr[r]`, both included, to
  /// manager port `RuleMstPort[r]`. Rules may not overlap; give a port several ranges with a rule
  /// for each.
  parameter  logic [NumRules-1:0][Cfg.AddrWidth-1:0] RuleFirstAddr = '0,
  parameter  logic [NumRules-1:0][Cfg.AddrWidth-1:0] RuleLastAddr  = '1,
  parameter  mst_idx_t [NumRules-1:0] RuleMstPort = '0,
  localparam tl_pkg::tl_cfg_t         MstCfg      = tl_pkg::tl_mux_cfg(Cfg, NumSlvPorts),
  localparam type slv_req_t = `TL_REQ_T(Cfg),
  localparam type slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type mst_req_t = `TL_REQ_T(MstCfg),
  localparam type mst_rsp_t = `TL_RSP_T(MstCfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  /// Subordinate ports, facing the masters.
  input  slv_req_t [NumSlvPorts-1:0] slv_reqs_i,
  output slv_rsp_t [NumSlvPorts-1:0] slv_rsps_o,
  /// Manager ports, facing the slaves.
  output mst_req_t [NumMstPorts-1:0] mst_reqs_o,
  input  mst_rsp_t [NumMstPorts-1:0] mst_rsps_i,
  /// Per subordinate port: send unmapped addresses to `default_mst_port_i` instead of denying them.
  input  logic [NumSlvPorts-1:0]     en_default_mst_port_i,
  input  mst_idx_t [NumSlvPorts-1:0] default_mst_port_i
);
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  // Demux select: the manager ports, then the error slave.
  localparam type sel_t = logic [chl_pkg::idx_width(NumMstPorts+1)-1:0];

  for (genvar r = 0; r < NumRules; r++) begin : gen_rule_check
    `CHL_STATIC_ASSERT(mst_port, RuleMstPort[r] < NumMstPorts, "RuleMstPort names no manager port")
  end

  // Links between demuxes and muxes, `[subordinate port][manager port]`.
  slv_req_t [NumSlvPorts-1:0][NumMstPorts-1:0] dmx_reqs, mux_reqs;
  slv_rsp_t [NumSlvPorts-1:0][NumMstPorts-1:0] dmx_rsps, mux_rsps;

  // ------------------------------------------------------------------------------------------------
  // Subordinate ports: decode and demux
  // ------------------------------------------------------------------------------------------------

  for (genvar i = 0; i < NumSlvPorts; i++) begin : gen_slv
    logic [chl_pkg::idx_width(NumRules)-1:0] dec_rule;
    logic dec_hit;
    sel_t sel;
    slv_req_t [NumMstPorts:0] reqs;
    slv_rsp_t [NumMstPorts:0] rsps;

    chl_addr_decode #(
      .AddrWidth(Cfg.AddrWidth),
      .NumRules (NumRules),
      .FirstAddr(RuleFirstAddr),
      .LastAddr (RuleLastAddr)
    ) i_dec (
      .addr_i (slv_reqs_i[i].a.address),
      .hit_o  (dec_hit),
      .match_o(),
      .idx_o  (dec_rule)
    );

    always_comb begin
      if (dec_hit) sel = sel_t'(RuleMstPort[dec_rule]);
      else if (en_default_mst_port_i[i]) sel = sel_t'(default_mst_port_i[i]);
      else sel = sel_t'(NumMstPorts);
    end

    tl_demux #(
      .Cfg     (Cfg),
      .NumPorts(NumMstPorts + 1)
    ) i_demux (
      .clk_i         (clk_i),
      .rst_ni        (rst_ni),
      .slv_req_i     (slv_reqs_i[i]),
      .slv_a_select_i(sel),
      .slv_rsp_o     (slv_rsps_o[i]),
      .mst_reqs_o    (reqs),
      .mst_rsps_i    (rsps)
    );

    tl_err_slv #(
      .Cfg(Cfg)
    ) i_err_slv (
      .clk_i    (clk_i),
      .rst_ni   (rst_ni),
      .slv_req_i(reqs[NumMstPorts]),
      .slv_rsp_o(rsps[NumMstPorts])
    );

    for (genvar j = 0; j < NumMstPorts; j++) begin : gen_link
      assign dmx_reqs[i][j] = reqs[j];
      assign rsps[j]        = dmx_rsps[i][j];

      tl_cut #(
        .Cfg    (Cfg),
        .NumCuts(NumCuts)
      ) i_cut (
        .clk_i    (clk_i),
        .rst_ni   (rst_ni),
        .slv_req_i(dmx_reqs[i][j]),
        .slv_rsp_o(dmx_rsps[i][j]),
        .mst_req_o(mux_reqs[i][j]),
        .mst_rsp_i(mux_rsps[i][j])
      );
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Manager ports: mux
  // ------------------------------------------------------------------------------------------------

  for (genvar j = 0; j < NumMstPorts; j++) begin : gen_mst
    slv_req_t [NumSlvPorts-1:0] reqs;
    slv_rsp_t [NumSlvPorts-1:0] rsps;

    for (genvar i = 0; i < NumSlvPorts; i++) begin : gen_link
      assign reqs[i]        = mux_reqs[i][j];
      assign mux_rsps[i][j] = rsps[i];
    end

    tl_mux #(
      .Cfg     (Cfg),
      .NumPorts(NumSlvPorts)
    ) i_mux (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .slv_reqs_i(reqs),
      .slv_rsps_o(rsps),
      .mst_req_o (mst_reqs_o[j]),
      .mst_rsp_i (mst_rsps_i[j])
    );
  end

endmodule
