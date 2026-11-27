// Binds `tl_assert` onto every port of the TileLink modules, so internal links (e.g. inside
// `tl_xbar`) are checked too. A violation stops the simulation with `$error`. Define
// `TL_ASSERT_NO_BIND` to leave the checkers out.
//
// Parameters resolve in the bound module, so each instance gets its own `Cfg`.

`ifndef TL_ASSERT_NO_BIND

bind tl_cut tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_slv (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(slv_req_i),
  .tl_rsp_i(slv_rsp_o)
);
bind tl_cut tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_mst (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(mst_req_o),
  .tl_rsp_i(mst_rsp_i)
);

bind tl_err_slv tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_slv (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(slv_req_i),
  .tl_rsp_i(slv_rsp_o)
);

bind tl_to_mem tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_slv (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(slv_req_i),
  .tl_rsp_i(slv_rsp_o)
);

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

bind tl_source_remap tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_slv (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(slv_req_i),
  .tl_rsp_i(slv_rsp_o)
);
bind tl_source_remap tl_assert #(
  .Cfg(MstCfg)
) i_tl_assert_mst (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(mst_req_o),
  .tl_rsp_i(mst_rsp_i)
);

bind tl_fifo tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_slv (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(slv_req_i),
  .tl_rsp_i(slv_rsp_o)
);
bind tl_fifo tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_mst (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(mst_req_o),
  .tl_rsp_i(mst_rsp_i)
);

bind tl_cdc tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_slv (
  .clk_i   (slv_clk_i),
  .rst_ni  (slv_rst_ni),
  .tl_req_i(slv_req_i),
  .tl_rsp_i(slv_rsp_o)
);
bind tl_cdc tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_mst (
  .clk_i   (mst_clk_i),
  .rst_ni  (mst_rst_ni),
  .tl_req_i(mst_req_o),
  .tl_rsp_i(mst_rsp_i)
);

bind tl_fragmenter tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_slv (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(slv_req_i),
  .tl_rsp_i(slv_rsp_o)
);
bind tl_fragmenter tl_assert #(
  .Cfg(MstCfg)
) i_tl_assert_mst (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(mst_req_o),
  .tl_rsp_i(mst_rsp_i)
);

bind tl_atomics tl_assert #(
  .Cfg(Cfg)
) i_tl_assert_slv (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(slv_req_i),
  .tl_rsp_i(slv_rsp_o)
);
bind tl_atomics tl_assert #(
  .Cfg(MstCfg)
) i_tl_assert_mst (
  .clk_i   (clk_i),
  .rst_ni  (rst_ni),
  .tl_req_i(mst_req_o),
  .tl_rsp_i(mst_rsp_i)
);

`endif // TL_ASSERT_NO_BIND
