// TileLink source remapper: maps a wide source onto `NumIds` IDs, e.g. after `tl_mux` or
// `tl_xbar`. The manager port's config is `tl_pkg::tl_source_remap_cfg(Cfg, NumIds)`.
//
// A: the first beat of a request takes the lowest free ID and stores its source in a table; the
// rest of a burst keeps that ID. With every ID taken, A stalls until a response frees one.
// D: each beat gets back the source stored for its ID. The last beat frees the ID. A response on
// a free ID answers the A beat on offer right now (§4.2) and gets that beat's source, so `d.source`
// depends on `a.source` combinationally.
//
// At most `NumIds` requests are in flight. The remapper adds no latency; A and D ready and valid
// pass through.

`include "tilelink/typedef.svh"
`include "chlotzli/registers.svh"

module tl_source_remap #(
  parameter  tl_pkg::tl_cfg_t Cfg       = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     NumIds    = 2,
  localparam tl_pkg::tl_cfg_t MstCfg    = tl_pkg::tl_source_remap_cfg(Cfg, NumIds),
  localparam type             slv_req_t = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type             mst_req_t = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t = `TL_RSP_T(MstCfg)
) (
  input  logic     clk_i,
  input  logic     rst_ni,
  /// Subordinate port, facing the master.
  input  slv_req_t slv_req_i,
  output slv_rsp_t slv_rsp_o,
  /// Manager port, facing the slave.
  output mst_req_t mst_req_o,
  input  mst_rsp_t mst_rsp_i
);
  import tl_pkg::*;
  typedef `TL_SOURCE_T(Cfg) source_t;
  typedef logic [MstCfg.MstWidth-1:0] id_t;
  typedef logic [tl_beat_cnt_width(Cfg)-1:0] cnt_t;

  logic [NumIds-1:0]    used_d, used_q; // IDs with a request in flight
  logic [NumIds-1:0]    take;           // ID taken by the A beat accepted now
  source_t [NumIds-1:0] table_q;        // source of each ID's request
  logic free_found;
  id_t  free_id;

  chl_find_first #(
    .Width(NumIds),
    .Value(chl_pkg::FindZero)
  ) i_free (
    .in_i   (used_q),
    .found_o(free_found),
    .idx_o  (free_id)
  );

  // ------------------------------------------------------------------------------------------------
  // A: take an ID on the first beat, keep it for the burst
  // ------------------------------------------------------------------------------------------------

  logic a_busy, a_go, a_hs, a_take;
  id_t  a_held, a_id;

  // During a burst its ID is already taken; a new request needs a free one.
  assign a_go   = a_busy || free_found;
  assign a_id   = a_busy ? a_held : free_id;
  assign a_hs   = slv_req_i.a_valid && mst_rsp_i.a_ready && a_go;
  assign a_take = a_hs && !a_busy;

  tl_burst_lock #(
    .Cfg  (Cfg),
    .sel_t(id_t)
  ) i_a_lock (
    .clk_i     (clk_i),
    .rst_ni    (rst_ni),
    .hs_i      (a_hs),
    .has_data_i(a_opcode_has_data(slv_req_i.a.opcode)),
    .size_i    (slv_req_i.a.size),
    .sel_i     (free_id),
    .busy_o    (a_busy),
    .sel_o     (a_held)
  );

  for (genvar i = 0; i < NumIds; i++) begin : gen_table
    assign take[i] = a_take && (free_id == id_t'(i));
    `CHL_FFL(table_q[i], slv_req_i.a.source, take[i], '0)
  end

  // ------------------------------------------------------------------------------------------------
  // D: restore the source, free the ID on the last beat
  // ------------------------------------------------------------------------------------------------

  id_t         d_id;
  cnt_t        d_cnt_d, d_cnt_q; // D beats of the response so far
  int unsigned d_beats;
  logic        d_hs, d_last;

  assign d_id    = mst_rsp_i.d.source;
  assign d_hs    = mst_rsp_i.d_valid && slv_req_i.d_ready;
  assign d_beats = tl_msg_beats(Cfg, d_opcode_has_data(mst_rsp_i.d.opcode), int'(mst_rsp_i.d.size));
  assign d_last  = (d_cnt_q == cnt_t'(d_beats - 1));

  always_comb begin
    d_cnt_d = d_cnt_q;
    if (d_hs) d_cnt_d = d_last ? '0 : d_cnt_q + 1;
    if (!tl_has_bursts(Cfg)) d_cnt_d = '0; // single beats: no state
  end

  // A response may finish in the cycle its request takes the ID, so the take comes first. It may
  // also finish before its request's A burst does: the ID is then free while the burst still uses
  // it, which is safe because no new request starts until the burst ends.
  always_comb begin
    used_d = used_q | take;
    if (d_hs && d_last) used_d[d_id] = 1'b0;
  end

  `CHL_FF(d_cnt_q, d_cnt_d, '0)
  `CHL_FF(used_q, used_d, '0)

  // ------------------------------------------------------------------------------------------------
  // Ports
  // ------------------------------------------------------------------------------------------------

  always_comb begin
    mst_req_o.a.opcode  = slv_req_i.a.opcode;
    mst_req_o.a.param   = slv_req_i.a.param;
    mst_req_o.a.size    = slv_req_i.a.size;
    mst_req_o.a.source  = a_id;
    mst_req_o.a.address = slv_req_i.a.address;
    mst_req_o.a.mask    = slv_req_i.a.mask;
    mst_req_o.a.data    = slv_req_i.a.data;
    mst_req_o.a.corrupt = slv_req_i.a.corrupt;
    mst_req_o.a_valid   = slv_req_i.a_valid && a_go;
    mst_req_o.d_ready   = slv_req_i.d_ready;
  end

  always_comb begin
    slv_rsp_o.a_ready   = mst_rsp_i.a_ready && a_go;
    slv_rsp_o.d.opcode  = mst_rsp_i.d.opcode;
    slv_rsp_o.d.param   = mst_rsp_i.d.param;
    slv_rsp_o.d.size    = mst_rsp_i.d.size;
    slv_rsp_o.d.source  = used_q[d_id] ? table_q[d_id] : slv_req_i.a.source;
    slv_rsp_o.d.sink    = mst_rsp_i.d.sink;
    slv_rsp_o.d.denied  = mst_rsp_i.d.denied;
    slv_rsp_o.d.data    = mst_rsp_i.d.data;
    slv_rsp_o.d.corrupt = mst_rsp_i.d.corrupt;
    slv_rsp_o.d_valid   = mst_rsp_i.d_valid;
  end

endmodule
