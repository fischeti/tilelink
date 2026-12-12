// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `tilelink/axi_typedef.svh`: its structs, named and anonymous, have the layout of
// `pulp-platform/axi`'s. Random request and response bits are assigned to PULP's structs, and
// every field must read the same on both sides.
`include "axi/typedef.svh"
`include "tilelink/axi_typedef.svh"

(* astli_test *)
module tb_tl_axi_typedef;
  import tl_axi_pkg::*;

  (* astli_sweep = "1, 8, 128" *)
  parameter int unsigned DataWidth = 8;
  (* astli_sweep = "1, 6" *)
  parameter int unsigned IdWidth = 1;

  localparam axi_cfg_t Cfg = axi_cfg(.data_width(DataWidth), .addr_width(48), .id_width(IdWidth),
                                     .user_width(3));
  `TL_AXI_TYPEDEF_ALL(tl, Cfg)
  localparam type anon_req_t = `TL_AXI_REQ_T(Cfg);
  localparam type anon_rsp_t = `TL_AXI_RSP_T(Cfg);

  typedef logic [Cfg.IdWidth-1:0] id_t;
  typedef logic [Cfg.AddrWidth-1:0] addr_t;
  typedef logic [Cfg.DataWidth*8-1:0] data_t;
  typedef logic [Cfg.DataWidth-1:0] strb_t;
  typedef logic [Cfg.UserWidth-1:0] user_t;
  `AXI_TYPEDEF_ALL(pulp, addr_t, id_t, data_t, strb_t, user_t)

  localparam int unsigned NRuns = 50;

  logic clk, rst_n;
  chl_tb_clk_rst #(
    .ResetCycles(1),
    .MaxCycles  (1000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  tl_req_t    tl_req;
  tl_rsp_t    tl_rsp;
  anon_req_t  anon_req;
  anon_rsp_t  anon_rsp;
  pulp_req_t  pulp_req;
  pulp_resp_t pulp_rsp;

  logic [$bits(tl_req_t)-1:0] req_bits;
  logic [$bits(tl_rsp_t)-1:0] rsp_bits;

  // One field of `x_req` or `x_rsp` against `pulp_req` or `pulp_rsp`.
  `define CHECK_REQ(x, f) \
    assert (x``_req.f == pulp_req.f) else $error(`"x``_req.f differs from PULP`");
  `define CHECK_RSP(x, f) \
    assert (x``_rsp.f == pulp_rsp.f) else $error(`"x``_rsp.f differs from PULP`");

  // Every field.
  `define CHECK_ALL(x)       \
    `CHECK_REQ(x, aw.id)     \
    `CHECK_REQ(x, aw.addr)   \
    `CHECK_REQ(x, aw.len)    \
    `CHECK_REQ(x, aw.size)   \
    `CHECK_REQ(x, aw.burst)  \
    `CHECK_REQ(x, aw.lock)   \
    `CHECK_REQ(x, aw.cache)  \
    `CHECK_REQ(x, aw.prot)   \
    `CHECK_REQ(x, aw.qos)    \
    `CHECK_REQ(x, aw.region) \
    `CHECK_REQ(x, aw.atop)   \
    `CHECK_REQ(x, aw.user)   \
    `CHECK_REQ(x, aw_valid)  \
    `CHECK_REQ(x, w.data)    \
    `CHECK_REQ(x, w.strb)    \
    `CHECK_REQ(x, w.last)    \
    `CHECK_REQ(x, w.user)    \
    `CHECK_REQ(x, w_valid)   \
    `CHECK_REQ(x, b_ready)   \
    `CHECK_REQ(x, ar.id)     \
    `CHECK_REQ(x, ar.addr)   \
    `CHECK_REQ(x, ar.len)    \
    `CHECK_REQ(x, ar.size)   \
    `CHECK_REQ(x, ar.burst)  \
    `CHECK_REQ(x, ar.lock)   \
    `CHECK_REQ(x, ar.cache)  \
    `CHECK_REQ(x, ar.prot)   \
    `CHECK_REQ(x, ar.qos)    \
    `CHECK_REQ(x, ar.region) \
    `CHECK_REQ(x, ar.user)   \
    `CHECK_REQ(x, ar_valid)  \
    `CHECK_REQ(x, r_ready)   \
    `CHECK_RSP(x, aw_ready)  \
    `CHECK_RSP(x, ar_ready)  \
    `CHECK_RSP(x, w_ready)   \
    `CHECK_RSP(x, b_valid)   \
    `CHECK_RSP(x, b.id)      \
    `CHECK_RSP(x, b.resp)    \
    `CHECK_RSP(x, b.user)    \
    `CHECK_RSP(x, r_valid)   \
    `CHECK_RSP(x, r.id)      \
    `CHECK_RSP(x, r.data)    \
    `CHECK_RSP(x, r.resp)    \
    `CHECK_RSP(x, r.last)    \
    `CHECK_RSP(x, r.user)

  initial begin
    assert ($bits(tl_req_t) == $bits(pulp_req_t)) else $error("request widths differ");
    assert ($bits(tl_rsp_t) == $bits(pulp_resp_t)) else $error("response widths differ");
    assert ($bits(anon_req_t) == $bits(pulp_req_t)) else $error("anonymous request width differs");
    assert ($bits(anon_rsp_t) == $bits(pulp_resp_t))
      else $error("anonymous response width differs");
    @(posedge rst_n);
    for (int unsigned n = 0; n < NRuns; n++) begin
      for (int unsigned i = 0; i < $bits(req_bits); i++) req_bits[i] = 1'($urandom());
      for (int unsigned i = 0; i < $bits(rsp_bits); i++) rsp_bits[i] = 1'($urandom());
      tl_req   = req_bits;
      tl_rsp   = rsp_bits;
      anon_req = req_bits;
      anon_rsp = rsp_bits;
      pulp_req = req_bits;
      pulp_rsp = rsp_bits;
      `CHECK_ALL(tl)
      `CHECK_ALL(anon)
      @(posedge clk);
    end
    $finish;
  end

  `undef CHECK_ALL
  `undef CHECK_REQ
  `undef CHECK_RSP

endmodule
