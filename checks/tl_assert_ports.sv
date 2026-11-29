// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// `tl_assert` on each of `NumPorts` links, e.g. the array ports of `tl_demux` and `tl_mux`. A `bind`
// cannot loop over an array port, so it binds this instead.

`include "tilelink/typedef.svh"

module tl_assert_ports #(
  parameter  tl_pkg::tl_cfg_t Cfg      = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     NumPorts = 1,
  parameter  bit  Fatal = 1'b1,
  localparam type req_t = `TL_REQ_T(Cfg),
  localparam type rsp_t = `TL_RSP_T(Cfg)
) (
  input logic clk_i,
  input logic rst_ni,
  input req_t [NumPorts-1:0] tl_reqs_i,
  input rsp_t [NumPorts-1:0] tl_rsps_i
);
  for (genvar i = 0; i < NumPorts; i++) begin : gen_port
    tl_assert #(
      .Cfg  (Cfg),
      .Fatal(Fatal)
    ) i_tl_assert (
      .clk_i   (clk_i),
      .rst_ni  (rst_ni),
      .tl_req_i(tl_reqs_i[i]),
      .tl_rsp_i(tl_rsps_i[i])
    );
  end
endmodule
