// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Link configs and address map of `example_soc`.
package example_soc_pkg;
  import tl_pkg::*;

  localparam int unsigned NumCpus    = 2;
  localparam int unsigned NumMasters = NumCpus + 2; // the CPUs, the DMA and the accelerator
  localparam int unsigned NumPeriphs = 2;

  // ------------------------------------------------------------------------------------------------
  // Masters
  // ------------------------------------------------------------------------------------------------

  // CPUs: 8-byte bus, 64-byte bursts, atomics up to 8 bytes, hints, 4 requests in flight.
  localparam tl_cfg_t CpuCfg = tl_uh_cfg(.data_width(8), .max_size(6), .mst_width(2),
                                         .atomic_size(3));
  // DMA, in its own clock domain: 16-byte bus, 64-byte bursts, no atomics, no hints.
  localparam tl_cfg_t DmaCfg = tl_uh_cfg(.data_width(16), .max_size(6), .mst_width(2),
                                         .atomics(1'b0), .hints(1'b0));
  // Accelerator: 4-byte bus, 32-byte bursts, atomics up to 4 bytes, no hints.
  localparam tl_cfg_t AccCfg = tl_uh_cfg(.data_width(4), .max_size(5), .mst_width(2), .hints(1'b0),
                                         .atomic_size(2));

  // The DMA and the accelerator after their width converters. The crossbar takes `CpuCfg` on every
  // port, which these must fit.
  localparam tl_cfg_t DmaBusCfg = tl_width_conv_cfg(DmaCfg, CpuCfg.DataWidth);
  localparam tl_cfg_t AccBusCfg = tl_upsizer_cfg(AccCfg, CpuCfg.DataWidth);

  // ------------------------------------------------------------------------------------------------
  // Slaves
  // ------------------------------------------------------------------------------------------------

  // The crossbar's manager ports: the source also holds the master's index.
  localparam tl_cfg_t BusCfg = tl_mux_cfg(CpuCfg, NumMasters);

  // Main memory: a 16-byte SRAM behind `tl_to_mem`.
  localparam tl_cfg_t MemCfg = tl_upsizer_cfg(BusCfg, 16);

  // Scratchpad: messages up to 16 bytes, no atomics, no hints.
  localparam tl_cfg_t SpmCfg     = tl_hint_term_cfg(tl_atomics_cfg(tl_fragmenter_cfg(BusCfg, 4)));
  localparam tl_cfg_t SpmPortCfg = tl_uh_cfg(.data_width(8), .max_size(4),
                                             .mst_width(BusCfg.MstWidth), .atomics(1'b0),
                                             .hints(1'b0));

  // Peripherals: TL-UL on a 4-byte bus, one source bit, in their own clock domain.
  localparam tl_cfg_t PeriphCfg     = tl_uh_to_ul_cfg(
      tl_downsizer_cfg(tl_source_remap_cfg(BusCfg, 2), 4)
  );
  localparam tl_cfg_t PeriphPortCfg = tl_ul_cfg(.data_width(4), .mst_width(1), .size_width(3));

  // ------------------------------------------------------------------------------------------------
  // Address map
  // ------------------------------------------------------------------------------------------------

  localparam logic [31:0] MemBase       = 32'h8000_0000;
  localparam logic [31:0] MemSize       = 32'h0001_0000;
  localparam logic [31:0] SpmBase       = 32'h1000_0000;
  localparam logic [31:0] SpmSize       = 32'h0000_4000;
  // Peripheral `i` is at `PeriphBase + i * PeriphSize`, then a disabled one, which denies every
  // request. The rest of the window is unmapped.
  localparam logic [31:0] PeriphBase    = 32'h2000_0000;
  localparam logic [31:0] PeriphSize    = 32'h0000_1000;
  localparam logic [31:0] PeriphWinSize = 32'h0001_0000;
endpackage
