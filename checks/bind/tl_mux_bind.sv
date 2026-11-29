// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Binds `tl_assert` onto every port of `tl_mux`. Define `TL_ASSERT_NO_BIND` to leave it out.
// One file per module, so a filelist for one top keeps only the binds it needs.

`ifndef TL_ASSERT_NO_BIND

bind tl_mux tl_assert_ports #(
  .Cfg     (Cfg),
  .NumPorts(NumPorts)
) i_tl_assert_slv (
  .clk_i    (clk_i),
  .rst_ni   (rst_ni),
  .tl_reqs_i(slv_reqs_i),
  .tl_rsps_i(slv_rsps_o)
);
bind tl_mux tl_assert #(
  .Cfg(MstCfg)
) i_tl_assert_mst (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(mst_req_o),
  .tl_rsp_i(mst_rsp_i)
);

`endif // TL_ASSERT_NO_BIND
