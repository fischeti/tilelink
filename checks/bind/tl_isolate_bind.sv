// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Binds `tl_assert` onto every port of `tl_isolate`.
// One file per module, so a filelist for one top keeps only the binds it needs.
// While isolated, the manager port is no link: its responses are ignored, so the checker sees none.

bind tl_isolate tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_slv (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(slv_req_i),
  .tl_rsp_i(slv_rsp_o)
);
bind tl_isolate tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_mst (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(mst_req_o),
  .tl_rsp_i(isolated_o ? rsp_t'('0) : mst_rsp_i)
);
