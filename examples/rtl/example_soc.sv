// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Example interconnect of a small SoC, with every tilelink module. Configs and address map are in
// `example_soc_pkg`.
//
//   CPU 0, CPU 1 ─────────────────────────────┐
//   DMA (dma_clk_i) ─ width_conv 16→8 ─ cdc ──┤
//   Accelerator ───── upsizer 4→8 ────────────┤
//                                          xbar 4×3
//   main memory  ─ fifo ─ upsizer 8→16 ─ to_mem ─────────────────────────── SRAM port
//   scratchpad   ─ fragmenter to 16 B ─ atomics ─ hint_term ─────────────── TL-UH port
//   peripherals  ─ cut ─ source_remap ─ downsizer 8→4 ─ uh_to_ul ─ cdc ─ xbar 1×3
//                                         (periph_clk_i)  ├ peripheral 0, 1: TL-UL ports
//                                                         └ err_slv: a disabled peripheral
//
// Unmapped addresses are denied by the crossbars.

`include "tilelink/typedef.svh"
`include "tilelink/assertions.svh"

module example_soc
  import tl_pkg::*;
  import example_soc_pkg::*;
#(
  localparam type cpu_req_t    = `TL_REQ_T(CpuCfg),
  localparam type cpu_rsp_t    = `TL_RSP_T(CpuCfg),
  localparam type dma_req_t    = `TL_REQ_T(DmaCfg),
  localparam type dma_rsp_t    = `TL_RSP_T(DmaCfg),
  localparam type acc_req_t    = `TL_REQ_T(AccCfg),
  localparam type acc_rsp_t    = `TL_RSP_T(AccCfg),
  localparam type spm_req_t    = `TL_REQ_T(SpmPortCfg),
  localparam type spm_rsp_t    = `TL_RSP_T(SpmPortCfg),
  localparam type periph_req_t = `TL_REQ_T(PeriphPortCfg),
  localparam type periph_rsp_t = `TL_RSP_T(PeriphPortCfg),
  localparam type mem_addr_t   = `TL_ADDR_T(MemCfg),
  localparam type mem_data_t   = `TL_DATA_T(MemCfg),
  localparam type mem_mask_t   = `TL_MASK_T(MemCfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic dma_clk_i,
  input  logic dma_rst_ni,
  input  logic periph_clk_i,
  input  logic periph_rst_ni,
  // Masters
  input  cpu_req_t [NumCpus-1:0] cpu_req_i,
  output cpu_rsp_t [NumCpus-1:0] cpu_rsp_o,
  input  dma_req_t  dma_req_i,
  output dma_rsp_t  dma_rsp_o,
  input  acc_req_t  acc_req_i,
  output acc_rsp_t  acc_rsp_o,
  // Main memory, SRAM-style, as at `tl_to_mem`
  output logic      mem_req_o,
  input  logic      mem_gnt_i,
  output mem_addr_t mem_addr_o,
  output logic      mem_we_o,
  output mem_data_t mem_wdata_o,
  output mem_mask_t mem_be_o,
  input  logic      mem_rvalid_i,
  input  mem_data_t mem_rdata_i,
  // Scratchpad
  output spm_req_t  spm_req_o,
  input  spm_rsp_t  spm_rsp_i,
  // Peripherals
  output periph_req_t [NumPeriphs-1:0] periph_req_o,
  input  periph_rsp_t [NumPeriphs-1:0] periph_rsp_i
);
  // The converted masters fit the crossbar's ports, and the slaves' links their ports.
  `TL_ASSERT_FITS(dma, DmaBusCfg, CpuCfg)
  `TL_ASSERT_FITS(acc, AccBusCfg, CpuCfg)
  `TL_ASSERT_FITS(spm, SpmCfg, SpmPortCfg)
  `TL_ASSERT_FITS(periph, PeriphCfg, PeriphPortCfg)

  // ------------------------------------------------------------------------------------------------
  // Masters to the crossbar
  // ------------------------------------------------------------------------------------------------

  typedef enum int unsigned {
    MstMem    = 0,
    MstSpm    = 1,
    MstPeriph = 2,
    NumSlaves
  } slave_e;

  `TL_TYPEDEF_ALL(dma_bus, DmaBusCfg)
  `TL_TYPEDEF_ALL(bus, BusCfg)

  cpu_req_t [NumMasters-1:0] xbar_req;
  cpu_rsp_t [NumMasters-1:0] xbar_rsp;
  bus_req_t [NumSlaves-1:0]  slv_req;
  bus_rsp_t [NumSlaves-1:0]  slv_rsp;

  assign xbar_req[NumCpus-1:0] = cpu_req_i;
  assign cpu_rsp_o             = xbar_rsp[NumCpus-1:0];

  dma_bus_req_t dma_req;
  dma_bus_rsp_t dma_rsp;

  tl_width_conv #(
    .Cfg         (DmaCfg),
    .MstDataWidth(DmaBusCfg.DataWidth)
  ) i_dma_width_conv (
    .clk_i    (dma_clk_i),
    .rst_ni   (dma_rst_ni),
    .slv_req_i(dma_req_i),
    .slv_rsp_o(dma_rsp_o),
    .mst_req_o(dma_req),
    .mst_rsp_i(dma_rsp)
  );

  tl_cdc #(
    .Cfg(DmaBusCfg)
  ) i_dma_cdc (
    .slv_clk_i (dma_clk_i),
    .slv_rst_ni(dma_rst_ni),
    .slv_req_i (dma_req),
    .slv_rsp_o (dma_rsp),
    .mst_clk_i (clk_i),
    .mst_rst_ni(rst_ni),
    .mst_req_o (xbar_req[NumCpus]),
    .mst_rsp_i (xbar_rsp[NumCpus])
  );

  tl_upsizer #(
    .Cfg         (AccCfg),
    .MstDataWidth(AccBusCfg.DataWidth)
  ) i_acc_upsizer (
    .clk_i,
    .rst_ni,
    .slv_req_i(acc_req_i),
    .slv_rsp_o(acc_rsp_o),
    .mst_req_o(xbar_req[NumCpus+1]),
    .mst_rsp_i(xbar_rsp[NumCpus+1])
  );

  tl_xbar #(
    .Cfg          (CpuCfg),
    .NumSlvPorts  (NumMasters),
    .NumMstPorts  (NumSlaves),
    .NumRules     (NumSlaves),
    .RuleFirstAddr({PeriphBase, SpmBase, MemBase}),
    .RuleLastAddr ({PeriphBase + PeriphWinSize - 1, SpmBase + SpmSize - 1, MemBase + MemSize - 1}),
    .RuleMstPort  ({2'(MstPeriph), 2'(MstSpm), 2'(MstMem)})
  ) i_xbar (
    .clk_i,
    .rst_ni,
    .slv_reqs_i           (xbar_req),
    .slv_rsps_o           (xbar_rsp),
    .mst_reqs_o           (slv_req),
    .mst_rsps_i           (slv_rsp),
    .en_default_mst_port_i('0),
    .default_mst_port_i   ('0)
  );

  // ------------------------------------------------------------------------------------------------
  // Main memory
  // ------------------------------------------------------------------------------------------------

  `TL_TYPEDEF_ALL(mem_tl, MemCfg)

  bus_req_t    mem_fifo_req;
  bus_rsp_t    mem_fifo_rsp;
  mem_tl_req_t mem_tl_req;
  mem_tl_rsp_t mem_tl_rsp;

  tl_fifo #(
    .Cfg(BusCfg)
  ) i_mem_fifo (
    .clk_i,
    .rst_ni,
    .slv_req_i(slv_req[MstMem]),
    .slv_rsp_o(slv_rsp[MstMem]),
    .mst_req_o(mem_fifo_req),
    .mst_rsp_i(mem_fifo_rsp)
  );

  tl_upsizer #(
    .Cfg         (BusCfg),
    .MstDataWidth(MemCfg.DataWidth)
  ) i_mem_upsizer (
    .clk_i,
    .rst_ni,
    .slv_req_i(mem_fifo_req),
    .slv_rsp_o(mem_fifo_rsp),
    .mst_req_o(mem_tl_req),
    .mst_rsp_i(mem_tl_rsp)
  );

  tl_to_mem #(
    .Cfg           (MemCfg),
    .MaxOutstanding(4)
  ) i_to_mem (
    .clk_i,
    .rst_ni,
    .slv_req_i(mem_tl_req),
    .slv_rsp_o(mem_tl_rsp),
    .mem_req_o,
    .mem_gnt_i,
    .mem_addr_o,
    .mem_we_o,
    .mem_wdata_o,
    .mem_be_o,
    .mem_rvalid_i,
    .mem_rdata_i
  );

  // ------------------------------------------------------------------------------------------------
  // Scratchpad
  // ------------------------------------------------------------------------------------------------

  localparam tl_cfg_t SpmFragCfg = tl_fragmenter_cfg(BusCfg, SpmCfg.MaxSize);
  localparam tl_cfg_t SpmAmoCfg  = tl_atomics_cfg(SpmFragCfg);
  `TL_TYPEDEF_ALL(spm_frag, SpmFragCfg)
  `TL_TYPEDEF_ALL(spm_amo, SpmAmoCfg)

  spm_frag_req_t spm_frag_req;
  spm_frag_rsp_t spm_frag_rsp;
  spm_amo_req_t  spm_amo_req;
  spm_amo_rsp_t  spm_amo_rsp;

  tl_fragmenter #(
    .Cfg    (BusCfg),
    .MaxSize(SpmCfg.MaxSize)
  ) i_spm_fragmenter (
    .clk_i,
    .rst_ni,
    .slv_req_i(slv_req[MstSpm]),
    .slv_rsp_o(slv_rsp[MstSpm]),
    .mst_req_o(spm_frag_req),
    .mst_rsp_i(spm_frag_rsp)
  );

  tl_atomics #(
    .Cfg(SpmFragCfg)
  ) i_spm_atomics (
    .clk_i,
    .rst_ni,
    .slv_req_i(spm_frag_req),
    .slv_rsp_o(spm_frag_rsp),
    .mst_req_o(spm_amo_req),
    .mst_rsp_i(spm_amo_rsp)
  );

  tl_hint_term #(
    .Cfg(SpmAmoCfg)
  ) i_spm_hint_term (
    .clk_i,
    .rst_ni,
    .slv_req_i(spm_amo_req),
    .slv_rsp_o(spm_amo_rsp),
    .mst_req_o(spm_req_o),
    .mst_rsp_i(spm_rsp_i)
  );

  // ------------------------------------------------------------------------------------------------
  // Peripherals
  // ------------------------------------------------------------------------------------------------

  localparam tl_cfg_t PeriphRemapCfg  = tl_source_remap_cfg(BusCfg, 2);
  localparam tl_cfg_t PeriphNarrowCfg = tl_downsizer_cfg(PeriphRemapCfg, PeriphCfg.DataWidth);
  `TL_TYPEDEF_ALL(periph_remap, PeriphRemapCfg)
  `TL_TYPEDEF_ALL(periph_narrow, PeriphNarrowCfg)

  typedef enum int unsigned {
    PeriphOff = NumPeriphs, // the disabled peripheral, after the others
    NumPeriphPorts
  } periph_port_e;

  bus_req_t           periph_cut_req;
  bus_rsp_t           periph_cut_rsp;
  periph_remap_req_t  periph_remap_req;
  periph_remap_rsp_t  periph_remap_rsp;
  periph_narrow_req_t periph_narrow_req;
  periph_narrow_rsp_t periph_narrow_rsp;
  periph_req_t        periph_ul_req, periph_cdc_req;
  periph_rsp_t        periph_ul_rsp, periph_cdc_rsp;
  periph_req_t [NumPeriphPorts-1:0] periph_req;
  periph_rsp_t [NumPeriphPorts-1:0] periph_rsp;

  tl_cut #(
    .Cfg(BusCfg)
  ) i_periph_cut (
    .clk_i,
    .rst_ni,
    .slv_req_i(slv_req[MstPeriph]),
    .slv_rsp_o(slv_rsp[MstPeriph]),
    .mst_req_o(periph_cut_req),
    .mst_rsp_i(periph_cut_rsp)
  );

  tl_source_remap #(
    .Cfg   (BusCfg),
    .NumIds(2)
  ) i_periph_source_remap (
    .clk_i,
    .rst_ni,
    .slv_req_i(periph_cut_req),
    .slv_rsp_o(periph_cut_rsp),
    .mst_req_o(periph_remap_req),
    .mst_rsp_i(periph_remap_rsp)
  );

  tl_downsizer #(
    .Cfg         (PeriphRemapCfg),
    .MstDataWidth(PeriphCfg.DataWidth)
  ) i_periph_downsizer (
    .clk_i,
    .rst_ni,
    .slv_req_i(periph_remap_req),
    .slv_rsp_o(periph_remap_rsp),
    .mst_req_o(periph_narrow_req),
    .mst_rsp_i(periph_narrow_rsp)
  );

  tl_uh_to_ul #(
    .Cfg(PeriphNarrowCfg)
  ) i_periph_uh_to_ul (
    .clk_i,
    .rst_ni,
    .slv_req_i(periph_narrow_req),
    .slv_rsp_o(periph_narrow_rsp),
    .mst_req_o(periph_ul_req),
    .mst_rsp_i(periph_ul_rsp)
  );

  tl_cdc #(
    .Cfg(PeriphCfg)
  ) i_periph_cdc (
    .slv_clk_i (clk_i),
    .slv_rst_ni(rst_ni),
    .slv_req_i (periph_ul_req),
    .slv_rsp_o (periph_ul_rsp),
    .mst_clk_i (periph_clk_i),
    .mst_rst_ni(periph_rst_ni),
    .mst_req_o (periph_cdc_req),
    .mst_rsp_i (periph_cdc_rsp)
  );

  tl_xbar #(
    .Cfg          (PeriphCfg),
    .NumSlvPorts  (1),
    .NumMstPorts  (NumPeriphPorts),
    .NumRules     (NumPeriphPorts),
    .RuleFirstAddr({PeriphBase + 2 * PeriphSize, PeriphBase + PeriphSize, PeriphBase}),
    .RuleLastAddr ({PeriphBase + 3 * PeriphSize - 1, PeriphBase + 2 * PeriphSize - 1,
                    PeriphBase + PeriphSize - 1}),
    .RuleMstPort  ({2'(PeriphOff), 2'(1), 2'(0)})
  ) i_periph_xbar (
    .clk_i                (periph_clk_i),
    .rst_ni               (periph_rst_ni),
    .slv_reqs_i           (periph_cdc_req),
    .slv_rsps_o           (periph_cdc_rsp),
    .mst_reqs_o           (periph_req),
    .mst_rsps_i           (periph_rsp),
    .en_default_mst_port_i('0),
    .default_mst_port_i   ('0)
  );

  assign periph_req_o = periph_req[NumPeriphs-1:0];
  assign periph_rsp[NumPeriphs-1:0] = periph_rsp_i;

  tl_err_slv #(
    .Cfg(PeriphCfg)
  ) i_periph_off (
    .clk_i    (periph_clk_i),
    .rst_ni   (periph_rst_ni),
    .slv_req_i(periph_req[PeriphOff]),
    .slv_rsp_o(periph_rsp[PeriphOff])
  );
endmodule
