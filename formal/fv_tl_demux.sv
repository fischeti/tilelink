// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_demux`, for `just formal`: one demux under every master and slaves that keep
// to the protocol, which `tl_assert` assumes on every link, while it checks the demux's side of
// each, and every select below `NumPorts` on a first A beat.
//
// A beats go to the port of the select, held from the first beat of a burst, and take that port's
// `a_ready`. A D beat is taken from a port exactly when the subordinate port takes it, unchanged;
// while no D burst goes on, D is offered exactly while some port offers, and during one only its
// port gets through. The covers show a burst on A, responses from two ports competing, and a D
// burst held while another port waits.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module fv_tl_demux #(
  parameter  int unsigned NumPorts  = 2,
  parameter  bit          Bursts    = 1'b1,
  parameter  int unsigned MstWidth  = 2,
  parameter  int unsigned DataWidth = 2,
  localparam tl_pkg::tl_cfg_t Cfg      = tl_fv_pkg::fv_cfg(Bursts, MstWidth, DataWidth),
  localparam type             req_t    = `TL_REQ_T(Cfg),
  localparam type             rsp_t    = `TL_RSP_T(Cfg),
  localparam type             select_t = logic [chl_pkg::idx_width(NumPorts)-1:0]
) (
  input logic    clk_i,
  input logic    rst_ni,
  input req_t    slv_req_i,
  input select_t slv_a_select_i,
  input rsp_t [NumPorts-1:0] mst_rsps_i
);
  rsp_t slv_rsp;
  req_t [NumPorts-1:0] mst_reqs;

  tl_demux #(
    .Cfg     (Cfg),
    .NumPorts(NumPorts)
  ) i_dut (
    .clk_i         (clk_i),
    .rst_ni        (rst_ni),
    .slv_req_i     (slv_req_i),
    .slv_a_select_i(slv_a_select_i),
    .slv_rsp_o     (slv_rsp),
    .mst_reqs_o    (mst_reqs),
    .mst_rsps_i    (mst_rsps_i)
  );

  `CHL_ASSUME_RESET_FIRST()

  tl_assert #(
    .Cfg      (Cfg),
    .AssumeMst(1'b1)
  ) i_chk_slv (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .tl_req_i(slv_req_i),
    .tl_rsp_i(slv_rsp)
  );

  for (genvar i = 0; i < NumPorts; i++) begin : gen_chk_mst
    tl_assert #(
      .Cfg      (Cfg),
      .AssumeSlv(1'b1)
    ) i_chk (
      .clk_i   (clk_i),
      .rst_ni  (rst_ni),
      .tl_req_i(mst_reqs[i]),
      .tl_rsp_i(mst_rsps_i[i])
    );
  end

  logic a_burst, d_burst;
  assign a_burst = (i_chk_slv.a_left_q != '0);
  assign d_burst = (i_chk_slv.d_left_q != '0);

  `CHL_ASSUME(select_range, !(slv_req_i.a_valid && !a_burst) || (slv_a_select_i < NumPorts),
              "slv_a_select_i is not below NumPorts on a first A beat")

  // The select of the A burst and the port of the D burst, taken on their first beats.
  select_t             a_sel_q, d_port_q, a_sel, d_port;
  logic [NumPorts-1:0] d_valids, d_hs;
  logic d_any_valid;
  always_comb begin
    d_port      = '0;
    d_any_valid = 1'b0;
    for (int unsigned i = 0; i < NumPorts; i++) begin
      d_valids[i] = mst_rsps_i[i].d_valid;
      d_hs[i]     = mst_rsps_i[i].d_valid && mst_reqs[i].d_ready;
      d_any_valid |= d_valids[i];
      if (d_hs[i]) d_port = select_t'(i);
    end
  end
  assign a_sel = a_burst ? a_sel_q : slv_a_select_i;

  `CHL_FFL(a_sel_q, slv_a_select_i, i_chk_slv.a_new, '0)
  `CHL_FFL(d_port_q, d_port, i_chk_slv.d_new, '0)

  for (genvar i = 0; i < NumPorts; i++) begin : gen_port
    `CHL_ASSERT(
        a_route, (mst_reqs[i].a == slv_req_i.a) &&
                     (mst_reqs[i].a_valid == (slv_req_i.a_valid && (a_sel == i))), "an A beat does not go to the port of its select"
    )
    `CHL_ASSERT(d_taken, d_hs[i] == (slv_rsp.d_valid && slv_req_i.d_ready && (d_port == i)),
                "a D beat is taken from a port, but not by the subordinate port")
    `CHL_ASSERT(d_beat, !d_hs[i] || (slv_rsp.d == mst_rsps_i[i].d), "a D beat changes on its way")
    `CHL_ASSERT(d_locked, !(d_burst && (d_port_q != i)) || !mst_reqs[i].d_ready,
                "a port other than the D burst's gets d_ready")
  end

  `CHL_ASSERT(a_ready, slv_rsp.a_ready == ((a_sel < NumPorts) && mst_rsps_i[a_sel].a_ready),
              "a_ready is not the selected port's")
  `CHL_ASSERT(d_handshakes, (d_hs & (d_hs - 1'b1)) == '0, "D beats taken from two ports")
  `CHL_ASSERT(d_offered, slv_rsp.d_valid == (d_burst ? d_valids[d_port_q] : d_any_valid),
              "D is not offered exactly while a port offers it")

  `CHL_COVER(compete, &d_valids)
  if (Bursts) begin : gen_burst_covers
    `CHL_COVER(a_burst, a_burst && slv_req_i.a_valid && (slv_a_select_i != a_sel_q))
    `CHL_COVER(d_held, d_burst && (d_valids != (NumPorts'(1) << d_port_q)) &&
                       d_valids[d_port_q] && slv_req_i.d_ready)
  end
endmodule
