// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink FIFO: a `chl_fifo` of `ADepth` beats on A and `DDepth` beats on D. Each FIFO adds one
// cycle of latency and cuts all combinational paths of its channel; depth 0 is wires. From depth 2
// a channel runs at full throughput, depth 1 takes a beat every other cycle at most. Use `tl_cut`
// for a register slice at full throughput with no buffering.
//
// Beats pass through unchanged and in order. The `slv_` port faces the master, the `mst_` port
// faces the slave.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"

module tl_fifo #(
  parameter  tl_pkg::tl_cfg_t Cfg      = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     ADepth   = 2,
  parameter  int unsigned     DDepth   = 2,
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

  if (ADepth == 0) begin : gen_a_wires
    assign mst_req_o.a       = slv_req_i.a;
    assign mst_req_o.a_valid = slv_req_i.a_valid;
    assign slv_rsp_o.a_ready = mst_rsp_i.a_ready;
  end else begin : gen_a_fifo
    chl_fifo #(
      .data_t(chan_a_t),
      .Depth (ADepth)
    ) i_fifo_a (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .flush_i(1'b0),
      .valid_i(slv_req_i.a_valid),
      .ready_o(slv_rsp_o.a_ready),
      .data_i (slv_req_i.a),
      .valid_o(mst_req_o.a_valid),
      .ready_i(mst_rsp_i.a_ready),
      .data_o (mst_req_o.a),
      .count_o()
    );
  end

  if (DDepth == 0) begin : gen_d_wires
    assign slv_rsp_o.d       = mst_rsp_i.d;
    assign slv_rsp_o.d_valid = mst_rsp_i.d_valid;
    assign mst_req_o.d_ready = slv_req_i.d_ready;
  end else begin : gen_d_fifo
    chl_fifo #(
      .data_t(chan_d_t),
      .Depth (DDepth)
    ) i_fifo_d (
      .clk_i  (clk_i),
      .rst_ni (rst_ni),
      .flush_i(1'b0),
      .valid_i(mst_rsp_i.d_valid),
      .ready_o(mst_req_o.d_ready),
      .data_i (mst_rsp_i.d),
      .valid_o(slv_rsp_o.d_valid),
      .ready_i(slv_req_i.d_ready),
      .data_o (slv_rsp_o.d),
      .count_o()
    );
  end

endmodule
