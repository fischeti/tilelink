// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink register slice. Each of the `NumCuts` stages cuts all combinational paths between its
// ports and adds one cycle of latency per channel, at full throughput. `NumCuts = 0` is plain wires.
// Beats pass through unchanged and in order.
//
// A and D are independent, so a stage is one `chl_cut` per channel. The `slv_` port faces the
// master, the `mst_` port faces the slave.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"

module tl_cut #(
  parameter  tl_pkg::tl_cfg_t Cfg      = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     NumCuts  = 1,
  localparam type             req_t    = `TL_REQ_T(Cfg),
  localparam type             rsp_t    = `TL_RSP_T(Cfg),
  localparam type             chan_a_t = `TL_CHAN_A_T(Cfg),
  localparam type             chan_d_t = `TL_CHAN_D_T(Cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  /// Subordinate port, facing the master.
  input  req_t slv_req_i,
  output rsp_t slv_rsp_o,
  /// Manager port, facing the slave.
  output req_t mst_req_o,
  input  rsp_t mst_rsp_i
);
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  // Signals between stages. Index 0 is the subordinate port, index `NumCuts` the manager port.
  chan_a_t a[NumCuts+1];
  logic    a_valid[NumCuts+1];
  logic    a_ready[NumCuts+1];
  chan_d_t d[NumCuts+1];
  logic    d_valid[NumCuts+1];
  logic    d_ready[NumCuts+1];

  assign a[0]       = slv_req_i.a;
  assign a_valid[0] = slv_req_i.a_valid;
  assign d_ready[0] = slv_req_i.d_ready;
  assign slv_rsp_o  = '{d: d[0], d_valid: d_valid[0], a_ready: a_ready[0]};

  assign d[NumCuts]       = mst_rsp_i.d;
  assign d_valid[NumCuts] = mst_rsp_i.d_valid;
  assign a_ready[NumCuts] = mst_rsp_i.a_ready;
  assign mst_req_o        = '{a: a[NumCuts], a_valid: a_valid[NumCuts], d_ready: d_ready[NumCuts]};

  for (genvar i = 0; i < NumCuts; i++) begin : gen_cut
    // A channel: towards the manager port.
    chl_cut #(
      .data_t(chan_a_t)
    ) i_cut_a (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .valid_i(a_valid[i]),
      .ready_o(a_ready[i]),
      .data_i (a[i]),
      .valid_o(a_valid[i+1]),
      .ready_i(a_ready[i+1]),
      .data_o (a[i+1])
    );

    // D channel: towards the subordinate port.
    chl_cut #(
      .data_t(chan_d_t)
    ) i_cut_d (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .valid_i(d_valid[i+1]),
      .ready_o(d_ready[i+1]),
      .data_i (d[i+1]),
      .valid_o(d_valid[i]),
      .ready_i(d_ready[i]),
      .data_o (d[i])
    );
  end

endmodule
