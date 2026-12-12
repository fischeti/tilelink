// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_mux`, for `just formal`: one mux under every set of masters and every slave
// that keep to the protocol, which `tl_assert` assumes on every link, while it checks the mux's
// side of each.
//
// An A beat is taken on the manager port exactly when one subordinate port's is, unchanged but for
// the port index in the upper source bits. While no A burst goes on, A is offered exactly while
// some port offers, and during one only its port gets through. Each D beat goes to the port in its
// upper source bits, with them removed, and takes that port's `d_ready`. The covers show every port
// competing for A, an A burst held while another port waits, and a response to each port.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module fv_tl_mux #(
  parameter  int unsigned NumPorts  = 2,
  parameter  bit          Bursts    = 1'b1,
  parameter  int unsigned MstWidth  = 1,
  parameter  int unsigned DataWidth = 2,
  localparam tl_pkg::tl_cfg_t Cfg       = tl_fv_pkg::fv_cfg(Bursts, MstWidth, DataWidth),
  localparam tl_pkg::tl_cfg_t MstCfg    = tl_pkg::tl_mux_cfg(Cfg, NumPorts),
  localparam type             slv_req_t = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type             mst_req_t = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t = `TL_RSP_T(MstCfg)
) (
  input logic clk_i,
  input logic rst_ni,
  input slv_req_t [NumPorts-1:0] slv_reqs_i,
  input mst_rsp_t mst_rsp_i
);
  localparam int unsigned PortW = $clog2(NumPorts);

  typedef logic [(PortW>0 ? PortW : 1)-1:0] port_t;

  slv_rsp_t [NumPorts-1:0] slv_rsps;
  mst_req_t mst_req;

  tl_mux #(
    .Cfg     (Cfg),
    .NumPorts(NumPorts)
  ) i_dut (
    .clk_i     (clk_i),
    .rst_ni    (rst_ni),
    .slv_reqs_i(slv_reqs_i),
    .slv_rsps_o(slv_rsps),
    .mst_req_o (mst_req),
    .mst_rsp_i (mst_rsp_i)
  );

  `CHL_ASSUME_RESET_FIRST()

  for (genvar i = 0; i < NumPorts; i++) begin : gen_chk_slv
    tl_assert #(
      .Cfg      (Cfg),
      .AssumeMst(1'b1)
    ) i_chk (
      .clk_i   (clk_i),
      .rst_ni  (rst_ni),
      .tl_req_i(slv_reqs_i[i]),
      .tl_rsp_i(slv_rsps[i])
    );
  end

  tl_assert #(
    .Cfg      (MstCfg),
    .AssumeSlv(1'b1)
  ) i_chk_mst (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .tl_req_i(mst_req),
    .tl_rsp_i(mst_rsp_i)
  );

  // The port of an A beat and of a D beat, by their upper source bits.
  port_t a_port, d_port, a_port_q;
  assign a_port = (PortW > 0) ? port_t'(mst_req.a.source >> Cfg.MstWidth) : '0;
  assign d_port = (PortW > 0) ? port_t'(mst_rsp_i.d.source >> Cfg.MstWidth) : '0;

  logic a_burst;
  assign a_burst = (i_chk_mst.a_left_q != '0);
  `CHL_FFL(a_port_q, a_port, i_chk_mst.a_new, '0)

  logic [NumPorts-1:0] a_valids, a_hs;
  logic a_any_valid;
  always_comb begin
    a_any_valid = 1'b0;
    for (int unsigned i = 0; i < NumPorts; i++) begin
      a_valids[i] = slv_reqs_i[i].a_valid;
      a_hs[i]     = slv_reqs_i[i].a_valid && slv_rsps[i].a_ready;
      a_any_valid |= a_valids[i];
    end
  end

  logic mst_a_hs;
  assign mst_a_hs = mst_req.a_valid && mst_rsp_i.a_ready;

  for (genvar i = 0; i < NumPorts; i++) begin : gen_port
    `CHL_ASSERT(a_taken, a_hs[i] == (mst_a_hs && (a_port == i)),
                "an A beat is taken from a port, but not on the manager port")
    `CHL_ASSERT(
        a_beat, !a_hs[i] ||
                    ((mst_req.a.opcode == slv_reqs_i[i].a.opcode) &&
                     (mst_req.a.param == slv_reqs_i[i].a.param) &&
                     (mst_req.a.size == slv_reqs_i[i].a.size) &&
                     (mst_req.a.source[Cfg.MstWidth-1:0] == slv_reqs_i[i].a.source) &&
                     (mst_req.a.address == slv_reqs_i[i].a.address) &&
                     (mst_req.a.mask == slv_reqs_i[i].a.mask) &&
                     (mst_req.a.data == slv_reqs_i[i].a.data) &&
                     (mst_req.a.corrupt == slv_reqs_i[i].a.corrupt)), "an A beat changes on its way, or its source loses the port's"
    )
    `CHL_ASSERT(
        d_route, (slv_rsps[i].d_valid == (mst_rsp_i.d_valid && (d_port == i))) &&
                     (slv_rsps[i].d.opcode == mst_rsp_i.d.opcode) &&
                     (slv_rsps[i].d.param == mst_rsp_i.d.param) &&
                     (slv_rsps[i].d.size == mst_rsp_i.d.size) &&
                     (slv_rsps[i].d.source == mst_rsp_i.d.source[Cfg.MstWidth-1:0]) &&
                     (slv_rsps[i].d.sink == mst_rsp_i.d.sink) &&
                     (slv_rsps[i].d.denied == mst_rsp_i.d.denied) &&
                     (slv_rsps[i].d.data == mst_rsp_i.d.data) &&
                     (slv_rsps[i].d.corrupt == mst_rsp_i.d.corrupt), "a D beat does not go to the port in its source, unchanged"
    )
    `CHL_COVER(d_port, mst_rsp_i.d_valid && mst_req.d_ready && (d_port == i))
  end

  `CHL_ASSERT(d_ready, mst_req.d_ready == ((d_port < NumPorts) && slv_reqs_i[d_port].d_ready),
              "d_ready is not the port's of the D beat")
  `CHL_ASSERT(a_offered, mst_req.a_valid == (a_burst ? a_valids[a_port_q] : a_any_valid),
              "A is not offered exactly while a port offers it")

  `CHL_COVER(compete, &a_valids)
  if (Bursts && (NumPorts > 1)) begin : gen_burst_covers
    `CHL_COVER(a_held, a_burst && (a_valids != (NumPorts'(1) << a_port_q)) && a_valids[a_port_q] &&
                       mst_rsp_i.a_ready)
  end
endmodule
