// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink demultiplexer: one subordinate port to `NumPorts` manager ports.
//
// A: each message goes to the port given by `slv_a_select_i`. The select is taken on the first beat
// and held for the rest of a burst, so later beats may carry any select.
// D: responses from all ports are arbitrated round robin. A multi-beat response keeps the D channel
// until its last beat, since beats of different messages may not interleave (spec §4.2).
//
// Each source has at most one request in flight, so responses need no ordering and the demux keeps
// no per-source state. A and D are independent; the demux adds no latency. Add `tl_cut` to cut paths.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"

module tl_demux #(
  parameter  tl_pkg::tl_cfg_t Cfg      = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     NumPorts = 2,
  localparam type             req_t    = `TL_REQ_T(Cfg),
  localparam type             rsp_t    = `TL_RSP_T(Cfg),
  localparam type             select_t = logic [chl_pkg::idx_width(NumPorts)-1:0]
) (
  input  logic    clk_i,
  input  logic    rst_ni,
  /// Subordinate port, facing the master.
  input  req_t    slv_req_i,
  /// Manager port for the A beat on `slv_req_i`. Must be below `NumPorts` while `a_valid` is high.
  input  select_t slv_a_select_i,
  output rsp_t    slv_rsp_o,
  /// Manager ports, facing the slaves.
  output req_t [NumPorts-1:0] mst_reqs_o,
  input  rsp_t [NumPorts-1:0] mst_rsps_i
);
  import tl_pkg::*;
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  localparam type chan_d_t = `TL_CHAN_D_T(Cfg);

  // ------------------------------------------------------------------------------------------------
  // A: route by select, held during a burst
  // ------------------------------------------------------------------------------------------------

  select_t a_held, a_sel;
  logic    a_busy, a_hs;

  assign a_sel = a_busy ? a_held : slv_a_select_i;
  assign a_hs  = slv_req_i.a_valid && slv_rsp_o.a_ready;

  tl_burst_lock #(
    .Cfg  (Cfg),
    .sel_t(select_t)
  ) i_a_lock (
    .clk_i     (clk_i),
    .rst_ni    (rst_ni),
    .hs_i      (a_hs),
    .has_data_i(a_opcode_has_data(slv_req_i.a.opcode)),
    .size_i    (slv_req_i.a.size),
    .sel_i     (slv_a_select_i),
    .busy_o    (a_busy),
    .sel_o     (a_held)
  );

`ifndef SYNTHESIS
  `CHL_ASSERT(a_select_in_range, slv_req_i.a_valid |-> (a_sel < NumPorts),
              "slv_a_select_i is not below NumPorts")
`endif // SYNTHESIS

  // ------------------------------------------------------------------------------------------------
  // D: round-robin arbitration, locked during a burst
  // ------------------------------------------------------------------------------------------------

  select_t d_held;
  logic    d_busy;
  logic [NumPorts-1:0]    d_valid, d_req, d_gnt;
  chan_d_t [NumPorts-1:0] d_in;
  chan_d_t d_out;
  logic    d_out_valid;
  select_t d_idx;
  logic    d_hs;

  for (genvar i = 0; i < NumPorts; i++) begin : gen_d_in
    assign d_valid[i] = mst_rsps_i[i].d_valid;
    assign d_in[i]    = mst_rsps_i[i].d;
  end

  // During a burst only its port may win. The arbiter grants only ports that request, so a masked
  // port never sees `d_ready`.
  assign d_req = d_busy ? (d_valid & (NumPorts'(1) << d_held)) : d_valid;

  // A port may lower its valid before the beat is taken (§4.1); the arbiter then chooses again.
  chl_stream_arbiter #(
    .data_t(chan_d_t),
    .NumIn (NumPorts)
  ) i_d_arb (
    .clk_i  (clk_i),
    .rst_ni (rst_ni),
    .valid_i(d_req),
    .ready_o(d_gnt),
    .data_i (d_in),
    .valid_o(d_out_valid),
    .ready_i(slv_req_i.d_ready),
    .data_o (d_out),
    .idx_o  (d_idx)
  );

  assign d_hs = d_out_valid && slv_req_i.d_ready;

  tl_burst_lock #(
    .Cfg  (Cfg),
    .sel_t(select_t)
  ) i_d_lock (
    .clk_i     (clk_i),
    .rst_ni    (rst_ni),
    .hs_i      (d_hs),
    .has_data_i(d_opcode_has_data(d_out.opcode)),
    .size_i    (d_out.size),
    .sel_i     (d_idx),
    .busy_o    (d_busy),
    .sel_o     (d_held)
  );

  // ------------------------------------------------------------------------------------------------
  // Ports
  // ------------------------------------------------------------------------------------------------

  always_comb begin
    for (int unsigned i = 0; i < NumPorts; i++) begin
      mst_reqs_o[i].a       = slv_req_i.a;
      mst_reqs_o[i].a_valid = slv_req_i.a_valid && (a_sel == select_t'(i));
      mst_reqs_o[i].d_ready = d_gnt[i];
    end
  end

  always_comb begin
    slv_rsp_o.a_ready = 1'b0;
    for (int unsigned i = 0; i < NumPorts; i++) begin
      if (a_sel == select_t'(i)) slv_rsp_o.a_ready = mst_rsps_i[i].a_ready;
    end
    slv_rsp_o.d       = d_out;
    slv_rsp_o.d_valid = d_out_valid;
  end

endmodule
