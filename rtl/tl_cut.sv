// TileLink register slice. Cuts all combinational paths between the two ports, adding one cycle of
// latency per channel at full throughput. Beats pass through unchanged and in order.
//
// A and D are independent, so this is one spill register per channel. The `slv_` port faces the
// master, the `mst_` port faces the slave.

`include "tilelink/typedef.svh"

module tl_cut #(
  parameter  tl_pkg::tl_cfg_t cfg      = tl_pkg::TlDefaultCfg,
  localparam type             req_t    = `TL_REQ_T(cfg),
  localparam type             rsp_t    = `TL_RSP_T(cfg),
  localparam type             chan_a_t = `TL_CHAN_A_T(cfg),
  localparam type             chan_d_t = `TL_CHAN_D_T(cfg)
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

  chan_a_t a_payload;
  logic    a_valid, a_ready;
  chan_d_t d_payload;
  logic    d_valid, d_ready;

  // A channel: subordinate port -> manager port.
  cc_spill_register #(
    .data_t (chan_a_t)
  ) i_cut_a (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .clr_i   (1'b0),
    .valid_i (slv_req_i.a_valid),
    .ready_o (a_ready),
    .data_i  (slv_req_i.a),
    .valid_o (a_valid),
    .ready_i (mst_rsp_i.a_ready),
    .data_o  (a_payload)
  );

  // D channel: manager port -> subordinate port.
  cc_spill_register #(
    .data_t (chan_d_t)
  ) i_cut_d (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .clr_i   (1'b0),
    .valid_i (mst_rsp_i.d_valid),
    .ready_o (d_ready),
    .data_i  (mst_rsp_i.d),
    .valid_o (d_valid),
    .ready_i (slv_req_i.d_ready),
    .data_o  (d_payload)
  );

  assign mst_req_o = '{a: a_payload, a_valid: a_valid, d_ready: d_ready};
  assign slv_rsp_o = '{d: d_payload, d_valid: d_valid, a_ready: a_ready};

endmodule
