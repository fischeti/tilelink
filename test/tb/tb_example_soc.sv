// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `example_soc`, the interconnect of every tilelink module, in three clock domains.
//   * Random traffic from the two CPUs, the DMA (in its own clock domain) and the accelerator, with
//     every opcode their links allow, 4 in flight each, into main memory (`mem_model`), the
//     scratchpad and the peripherals (out-of-order `tl_sim_mem`s, the peripherals in their own
//     clock domain). Scoreboards clean, with denied responses exactly for the disabled peripheral,
//     the holes and atomics larger than the peripherals' bus; every master reaches every region.
//     The bound checkers stop the run on a violation on any link inside the SoC.
`include "tilelink/typedef.svh"

(* astli_test *)
module tb_example_soc;
  import example_soc_pkg::*;

  localparam int unsigned NTxn       = 1000; // requests per master
  localparam int unsigned NumRegions = 7;

  // The system clock at 10 ns; a run that hangs fails after 2000000 of its cycles. The DMA at
  // 7.3 ns and the peripherals at 27 ns, each with its own phase and reset.
  logic clk, rst_n, dma_clk, dma_rst_n, periph_clk, periph_rst_n;
  chl_tb_clk_rst #(
    .ResetCycles(10),
    .MaxCycles  (2000000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );
  chl_tb_clk_rst #(
    .HalfPeriod (3.65),
    .Offset     (1.3),
    .ResetCycles(10)
  ) i_dma_clk_rst (
    .clk_o (dma_clk),
    .rst_no(dma_rst_n)
  );
  chl_tb_clk_rst #(
    .HalfPeriod (13.5),
    .Offset     (2.9),
    .ResetCycles(10)
  ) i_periph_clk_rst (
    .clk_o (periph_clk),
    .rst_no(periph_rst_n)
  );

  // ------------------------------------------------------------------------------------------------
  // DUT and slaves
  // ------------------------------------------------------------------------------------------------

  `TL_TYPEDEF_ALL(cpu, CpuCfg)
  `TL_TYPEDEF_ALL(dma, DmaCfg)
  `TL_TYPEDEF_ALL(acc, AccCfg)
  `TL_TYPEDEF_ALL(spm, SpmPortCfg)
  `TL_TYPEDEF_ALL(periph, PeriphPortCfg)
  `TL_TYPEDEF_ALL(mem, MemCfg)

  cpu_req_t [NumCpus-1:0] cpu_req;
  cpu_rsp_t [NumCpus-1:0] cpu_rsp;
  dma_req_t dma_req;
  dma_rsp_t dma_rsp;
  acc_req_t acc_req;
  acc_rsp_t acc_rsp;
  spm_req_t spm_req;
  spm_rsp_t spm_rsp;
  periph_req_t [NumPeriphs-1:0] periph_req;
  periph_rsp_t [NumPeriphs-1:0] periph_rsp;

  logic      mem_req, mem_gnt, mem_we, mem_rvalid;
  mem_addr_t mem_addr;
  mem_data_t mem_wdata, mem_rdata;
  mem_mask_t mem_be;

  example_soc i_dut (
    .clk_i        (clk),
    .rst_ni       (rst_n),
    .dma_clk_i    (dma_clk),
    .dma_rst_ni   (dma_rst_n),
    .periph_clk_i (periph_clk),
    .periph_rst_ni(periph_rst_n),
    .cpu_req_i    (cpu_req),
    .cpu_rsp_o    (cpu_rsp),
    .dma_req_i    (dma_req),
    .dma_rsp_o    (dma_rsp),
    .acc_req_i    (acc_req),
    .acc_rsp_o    (acc_rsp),
    .mem_req_o    (mem_req),
    .mem_gnt_i    (mem_gnt),
    .mem_addr_o   (mem_addr),
    .mem_we_o     (mem_we),
    .mem_wdata_o  (mem_wdata),
    .mem_be_o     (mem_be),
    .mem_rvalid_i (mem_rvalid),
    .mem_rdata_i  (mem_rdata),
    .spm_req_o    (spm_req),
    .spm_rsp_i    (spm_rsp),
    .periph_req_o (periph_req),
    .periph_rsp_i (periph_rsp)
  );

  mem_model #(
    .AddrWidth(MemCfg.AddrWidth),
    .DataBytes(MemCfg.DataWidth)
  ) i_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .ideal_i (1'b0),
    .req_i   (mem_req),
    .gnt_o   (mem_gnt),
    .addr_i  (mem_addr),
    .we_i    (mem_we),
    .wdata_i (mem_wdata),
    .be_i    (mem_be),
    .rvalid_o(mem_rvalid),
    .rdata_o (mem_rdata)
  );

  tl_sim_mem #(
    .Cfg           (SpmPortCfg),
    .MaxOutstanding(4),
    .OutOfOrder    (1'b1),
    .MaxStall      (4)
  ) i_spm (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .inject_i(1'b0),
    .req_i   (spm_req),
    .rsp_o   (spm_rsp)
  );

  for (genvar i = 0; i < NumPeriphs; i++) begin : gen_periph
    tl_sim_mem #(
      .Cfg           (PeriphPortCfg),
      .MaxOutstanding(2),
      .OutOfOrder    (1'b1),
      .MaxStall      (2)
    ) i_periph (
      .clk_i   (periph_clk),
      .rst_ni  (periph_rst_n),
      .inject_i(1'b0),
      .req_i   (periph_req[i]),
      .rsp_o   (periph_rsp[i])
    );
  end

  // ------------------------------------------------------------------------------------------------
  // Masters
  // ------------------------------------------------------------------------------------------------

  // Index `NumCpus` is the DMA, `NumCpus + 1` the accelerator.
  logic        done[NumMasters];
  int unsigned n_msgs[NumMasters];
  int unsigned n_errors[NumMasters];
  int unsigned n_pending[NumMasters];
  int unsigned hits[NumMasters][NumRegions];

  for (genvar i = 0; i < NumCpus; i++) begin : gen_cpu
    example_soc_master #(
      .Cfg          (CpuCfg),
      .Idx          (i),
      .MaxBurstBeats(8),
      .NTxn         (NTxn)
    ) i_cpu (
      .clk_i      (clk),
      .rst_ni     (rst_n),
      .req_o      (cpu_req[i]),
      .rsp_i      (cpu_rsp[i]),
      .done_o     (done[i]),
      .n_msgs_o   (n_msgs[i]),
      .n_errors_o (n_errors[i]),
      .n_pending_o(n_pending[i]),
      .hits_o     (hits[i])
    );
  end

  example_soc_master #(
    .Cfg          (DmaCfg),
    .Idx          (NumCpus),
    .TA           (1.5ns),
    .TT           (6ns),
    .MaxBurstBeats(4),
    .NTxn         (NTxn)
  ) i_dma (
    .clk_i      (dma_clk),
    .rst_ni     (dma_rst_n),
    .req_o      (dma_req),
    .rsp_i      (dma_rsp),
    .done_o     (done[NumCpus]),
    .n_msgs_o   (n_msgs[NumCpus]),
    .n_errors_o (n_errors[NumCpus]),
    .n_pending_o(n_pending[NumCpus]),
    .hits_o     (hits[NumCpus])
  );

  example_soc_master #(
    .Cfg          (AccCfg),
    .Idx          (NumCpus + 1),
    .MaxBurstBeats(8),
    .NTxn         (NTxn)
  ) i_acc (
    .clk_i      (clk),
    .rst_ni     (rst_n),
    .req_o      (acc_req),
    .rsp_i      (acc_rsp),
    .done_o     (done[NumCpus+1]),
    .n_msgs_o   (n_msgs[NumCpus+1]),
    .n_errors_o (n_errors[NumCpus+1]),
    .n_pending_o(n_pending[NumCpus+1]),
    .hits_o     (hits[NumCpus+1])
  );

  // ------------------------------------------------------------------------------------------------
  // Checks
  // ------------------------------------------------------------------------------------------------

  initial begin
    foreach (done[i]) wait (done[i]);
    foreach (done[i]) begin
      automatic bit all_hit = 1'b1;
      foreach (hits[i][r]) if (hits[i][r] == 0) all_hit = 1'b0;
      assert ((n_errors[i] == 0) && (n_msgs[i] == NTxn) && (n_pending[i] == 0))
        else $error(
            "master %0d: %0d requests -> scoreboard clean: %0d errors, %0d checked, %0d pending", i,
            NTxn, n_errors[i], n_msgs[i], n_pending[i]
        );
      assert (all_hit)
        else $error("master %0d reaches every region: %0d/%0d/%0d/%0d/%0d/%0d/%0d requests", i,
                    hits[i][0], hits[i][1], hits[i][2], hits[i][3], hits[i][4], hits[i][5],
                    hits[i][6]);
    end
    $finish;
  end
endmodule
