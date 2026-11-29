// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Binds `tl_assert` onto every port of `tl_demux`. Define `TL_ASSERT_NO_BIND` to leave it out.
// One file per module, so a filelist for one top keeps only the binds it needs.

`ifndef TL_ASSERT_NO_BIND

bind tl_demux tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_slv (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(slv_req_i),
  .tl_rsp_i(slv_rsp_o)
);
bind tl_demux tl_assert_ports #(
  .Cfg     (Cfg),
  .NumPorts(NumPorts)
) i_tl_assert_mst (
  .clk_i    (clk_i),
  .rst_ni   (rst_ni),
  .tl_reqs_i(mst_reqs_o),
  .tl_rsps_i(mst_rsps_i)
);

`endif // TL_ASSERT_NO_BIND
