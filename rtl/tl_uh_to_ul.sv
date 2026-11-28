// TileLink TL-UH to TL-UL converter, for a TL-UL slave: `tl_hint_term` answers Intents,
// `tl_fragmenter` splits bursts into single beats, and `tl_atomics` turns atomics into Get and Put.
// The manager port's config is `tl_pkg::tl_uh_to_ul_cfg(Cfg)`: the same widths, one beat per
// message. Their limits apply: each split message costs a round trip per beat, an atomic larger
// than a beat is denied, and one atomic is handled at a time.
//
// Intents are answered first, so a large one gets its HintAck without being split.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"

module tl_uh_to_ul #(
  parameter  tl_pkg::tl_cfg_t Cfg       = tl_pkg::TlDefaultCfg,
  localparam tl_pkg::tl_cfg_t MstCfg    = tl_pkg::tl_uh_to_ul_cfg(Cfg),
  localparam type             slv_req_t = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type             mst_req_t = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t = `TL_RSP_T(MstCfg)
) (
  input  logic     clk_i,
  input  logic     rst_ni,
  /// Subordinate port, facing the TL-UH master.
  input  slv_req_t slv_req_i,
  output slv_rsp_t slv_rsp_o,
  /// Manager port, facing the TL-UL slave.
  output mst_req_t mst_req_o,
  input  mst_rsp_t mst_rsp_i
);
  `CHL_STATIC_ASSERT(level, Cfg.Level == tl_pkg::UH, "tl_uh_to_ul takes TL-UH")

  localparam int unsigned     LgBus   = $clog2(Cfg.DataWidth);
  // Between the fragmenter and the atomics adapter: TL-UH, one beat per message.
  localparam tl_pkg::tl_cfg_t FragCfg = tl_pkg::tl_fragmenter_cfg(Cfg, LgBus);

  slv_req_t hint_req;
  slv_rsp_t hint_rsp;
  localparam type frag_req_t = `TL_REQ_T(FragCfg);
  localparam type frag_rsp_t = `TL_RSP_T(FragCfg);

  frag_req_t frag_req, atom_req;
  frag_rsp_t frag_rsp, atom_rsp;

  tl_hint_term #(
    .Cfg(Cfg)
  ) i_hint_term (
    .clk_i    (clk_i),
    .rst_ni   (rst_ni),
    .slv_req_i(slv_req_i),
    .slv_rsp_o(slv_rsp_o),
    .mst_req_o(hint_req),
    .mst_rsp_i(hint_rsp)
  );

  tl_fragmenter #(
    .Cfg    (Cfg),
    .MaxSize(LgBus)
  ) i_fragmenter (
    .clk_i    (clk_i),
    .rst_ni   (rst_ni),
    .slv_req_i(hint_req),
    .slv_rsp_o(hint_rsp),
    .mst_req_o(frag_req),
    .mst_rsp_i(frag_rsp)
  );

  tl_atomics #(
    .Cfg(FragCfg)
  ) i_atomics (
    .clk_i    (clk_i),
    .rst_ni   (rst_ni),
    .slv_req_i(frag_req),
    .slv_rsp_o(frag_rsp),
    .mst_req_o(atom_req),
    .mst_rsp_i(atom_rsp)
  );

  // TL-UL has the same fields; only the config's level and largest size differ.
  assign mst_req_o = atom_req;
  assign atom_rsp  = mst_rsp_i;

endmodule
