// TileLink crossbar: `NumSlvPorts` subordinate ports (masters) to `NumMstPorts` manager ports
// (slaves).
//
// Each subordinate port decodes the A address with `addr_map_i` and routes the request through a
// `tl_demux`. An address that matches no rule goes to the port's default manager port if
// `en_default_mst_port_i` is set, else to a private `tl_err_slv`, which denies it. Each manager port
// collects requests from all subordinate ports with a `tl_mux`, which adds the subordinate port
// index to the source: the manager ports' config is `tl_pkg::tl_mux_cfg(Cfg, NumSlvPorts)`.
//
// `NumCuts` puts a `tl_cut` with that many stages on every link between a demux and a mux.

`include "tilelink/typedef.svh"

module tl_xbar #(
  parameter  tl_pkg::tl_cfg_t Cfg         = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     NumSlvPorts = 2,
  parameter  int unsigned     NumMstPorts = 2,
  parameter  int unsigned     NumRules    = 1,
  parameter  int unsigned     NumCuts     = 0,
  /// Manager port index, as in the address rules.
  localparam type             mst_idx_t   = logic [cc_pkg::idx_width(NumMstPorts)-1:0],
  /// Address rule, as for `cc_addr_decode`: `[start_addr, end_addr)` goes to manager port `idx`.
  parameter  type             rule_t      = struct packed {
    mst_idx_t idx;
    logic [Cfg.AddrWidth-1:0] start_addr;
    logic [Cfg.AddrWidth-1:0] end_addr;
  },
  localparam tl_pkg::tl_cfg_t MstCfg      = tl_pkg::tl_mux_cfg(Cfg, NumSlvPorts),
  localparam type             slv_req_t   = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t   = `TL_RSP_T(Cfg),
  localparam type             mst_req_t   = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t   = `TL_RSP_T(MstCfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  /// Subordinate ports, facing the masters.
  input  slv_req_t [NumSlvPorts-1:0] slv_reqs_i,
  output slv_rsp_t [NumSlvPorts-1:0] slv_rsps_o,
  /// Manager ports, facing the slaves.
  output mst_req_t [NumMstPorts-1:0] mst_reqs_o,
  input  mst_rsp_t [NumMstPorts-1:0] mst_rsps_i,
  /// Address map. On overlap, the rule at the higher index wins.
  input  rule_t [NumRules-1:0]       addr_map_i,
  /// Per subordinate port: send unmapped addresses to `default_mst_port_i` instead of denying them.
  input  logic [NumSlvPorts-1:0]     en_default_mst_port_i,
  input  mst_idx_t [NumSlvPorts-1:0] default_mst_port_i
);
  // Demux select: the manager ports, then the error slave.
  localparam type sel_t = logic [cc_pkg::idx_width(NumMstPorts+1)-1:0];

  // Links between demuxes and muxes, `[subordinate port][manager port]`.
  slv_req_t [NumSlvPorts-1:0][NumMstPorts-1:0] dmx_reqs, mux_reqs;
  slv_rsp_t [NumSlvPorts-1:0][NumMstPorts-1:0] dmx_rsps, mux_rsps;

  // ------------------------------------------------------------------------------------------------
  // Subordinate ports: decode and demux
  // ------------------------------------------------------------------------------------------------

  for (genvar i = 0; i < NumSlvPorts; i++) begin : gen_slv
    sel_t dec_idx, sel;
    logic dec_error;
    slv_req_t [NumMstPorts:0] reqs;
    slv_rsp_t [NumMstPorts:0] rsps;

    cc_addr_decode #(
      .NoIndices(NumMstPorts),
      .NoRules  (NumRules),
      .addr_t   (logic [Cfg.AddrWidth-1:0]),
      .idx_t    (sel_t),
      .rule_t   (rule_t)
    ) i_dec (
      .addr_i          (slv_reqs_i[i].a.address),
      .addr_map_i      (addr_map_i),
      .idx_o           (dec_idx),
      .dec_valid_o     (),
      .dec_error_o     (dec_error),
      .en_default_idx_i(en_default_mst_port_i[i]),
      .default_idx_i   (sel_t'(default_mst_port_i[i]))
    );

    assign sel = dec_error ? sel_t'(NumMstPorts) : dec_idx;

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
