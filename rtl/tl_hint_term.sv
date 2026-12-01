// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink hint terminator, for a slave without hints: each `Intent` is answered here with a
// HintAck and never reaches the slave. Everything else passes through unchanged. The manager port's
// config is `tl_pkg::tl_hint_term_cfg(Cfg)`: the same link without hints. On a link without hints
// the module is wires.
//
// A hint has no effect on memory, so its HintAck needs no order against other messages. One Intent
// is held at a time: the next waits, and so does everything behind it, until the HintAck is taken.
// The HintAck goes out between the slave's D messages, never inside a burst.
//
// Every Intent is answered, whatever its address: in front of an address decoder, one for an
// unmapped address gets a HintAck instead of the decoder's denied response.

`include "tilelink/typedef.svh"
`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_hint_term #(
  parameter  tl_pkg::tl_cfg_t Cfg    = tl_pkg::TlDefaultCfg,
  localparam tl_pkg::tl_cfg_t MstCfg = tl_pkg::tl_hint_term_cfg(Cfg),
  // Both ports have the same widths.
  localparam type             req_t  = `TL_REQ_T(Cfg),
  localparam type             rsp_t  = `TL_RSP_T(Cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  /// Subordinate port, facing the master.
  input  req_t slv_req_i,
  output rsp_t slv_rsp_o,
  /// Manager port, facing the slave: no Intents.
  output req_t mst_req_o,
  input  rsp_t mst_rsp_i
);
  import tl_pkg::*;
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)

  if (!Cfg.Hints) begin : gen_wires
    assign mst_req_o = slv_req_i;
    assign slv_rsp_o = mst_rsp_i;
  end else begin : gen_hints
    logic    pend_d, pend_q; // a HintAck is waiting to go out
    size_t   size_q;         // the Intent's size and source
    source_t source_q;

    logic intent, take, d_busy, local_d, mst_d_hs;

    // An Intent only ever starts a message, so it needs no burst tracking on A.
    assign intent   = (slv_req_i.a.opcode == Intent);
    assign take     = slv_req_i.a_valid && intent && !pend_q;
    // The HintAck goes out once no slave response is past its first beat.
    assign local_d  = pend_q && !d_busy;
    assign mst_d_hs = mst_rsp_i.d_valid && mst_req_o.d_ready;

    // `d_busy`: a response on the manager port is past its first beat.
    tl_burst_lock #(
      .Cfg  (Cfg),
      .sel_t(logic)
    ) i_d_lock (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .hs_i      (mst_d_hs),
      .has_data_i(d_opcode_has_data(mst_rsp_i.d.opcode)),
      .size_i    (mst_rsp_i.d.size),
      .sel_i     (1'b0),
      .busy_o    (d_busy),
      .sel_o     ()
    );

    always_comb begin
      mst_req_o         = slv_req_i;
      mst_req_o.a_valid = slv_req_i.a_valid && !intent;
      slv_rsp_o         = mst_rsp_i;
      slv_rsp_o.a_ready = intent ? !pend_q : mst_rsp_i.a_ready;
      if (local_d) begin
        mst_req_o.d_ready  = 1'b0;
        slv_rsp_o.d        = '0;
        slv_rsp_o.d.opcode = HintAck;
        slv_rsp_o.d.size   = size_q;
        slv_rsp_o.d.source = source_q;
        slv_rsp_o.d_valid  = 1'b1;
      end
    end

    always_comb begin
      pend_d = pend_q;
      if (local_d && slv_req_i.d_ready) pend_d = 1'b0;
      if (take) pend_d = 1'b1;
    end

    `CHL_FF(pend_q, pend_d, 1'b0)
    `CHL_FFL(size_q, slv_req_i.a.size, take, '0)
    `CHL_FFL(source_q, slv_req_i.a.source, take, '0)
  end

endmodule
