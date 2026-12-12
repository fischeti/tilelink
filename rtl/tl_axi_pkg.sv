// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// AXI4 link config and encodings, for the bridges between TileLink and AXI. The struct types from
// `tilelink/axi_typedef.svh` have the same layout as those of `pulp-platform/axi`, so the two
// connect without a cast.
package tl_axi_pkg;

  /// Config of one AXI4 link. Build it with `axi_cfg`. All fields are shape: they set the struct
  /// types.
  typedef struct packed {
    /// Width of the data bus in **bytes**, as in `tl_pkg::tl_cfg_t`. A power of two, at most 128.
    int unsigned DataWidth;
    /// Width of the address fields in bits.
    int unsigned AddrWidth;
    /// Width of the ID fields in bits.
    int unsigned IdWidth;
    /// Width of the user field of every channel in bits.
    int unsigned UserWidth;
  } axi_cfg_t;

  /// `AxBURST`.
  typedef enum logic [1:0] {
    BurstFixed = 2'b00,
    BurstIncr  = 2'b01,
    BurstWrap  = 2'b10
  } axi_burst_e;

  /// `BRESP` and `RRESP`.
  typedef enum logic [1:0] {
    RespOkay   = 2'b00,
    RespExOkay = 2'b01,
    RespSlvErr = 2'b10,
    RespDecErr = 2'b11
  } axi_resp_e;

  /// `AWATOP[5:4]`: the kind of atomic. Bit 3 is the endianness, 0 for little; bits 2:0 the
  /// operation, `axi_atop_op_e` for a load or store, 0 for AtomicSwap and 1 for AtomicCompare.
  typedef enum logic [1:0] {
    AtopNone    = 2'b00,
    AtopStore   = 2'b01,
    AtopLoad    = 2'b10,
    AtopSwapCmp = 2'b11
  } axi_atop_kind_e;

  /// `AWATOP[2:0]` of AtomicLoad and AtomicStore.
  typedef enum logic [2:0] {
    AtopAdd  = 3'b000,
    AtopClr  = 3'b001,
    AtopEor  = 3'b010,
    AtopSet  = 3'b011,
    AtopSMax = 3'b100,
    AtopSMin = 3'b101,
    AtopUMax = 3'b110,
    AtopUMin = 3'b111
  } axi_atop_op_e;

  /// AXI4 config. ID and user fields are at least one bit wide.
  function automatic axi_cfg_t axi_cfg(
    input int unsigned data_width,
    input int unsigned addr_width = 32,
    input int unsigned id_width   = 1,
    input int unsigned user_width = 1
  );
    axi_cfg_t c;
    c.DataWidth = data_width;
    c.AddrWidth = addr_width;
    c.IdWidth   = id_width;
    c.UserWidth = user_width;
    return c;
  endfunction

  /// True if `cfg` is consistent: a power-of-two data width of at most 128 bytes, and no field
  /// narrower than a bit.
  function automatic bit axi_cfg_valid(input axi_cfg_t cfg);
    int unsigned lg_bus = $clog2(cfg.DataWidth);
    if ((cfg.DataWidth == 0) || ((1 << lg_bus) != cfg.DataWidth)) return 0;
    return (cfg.DataWidth <= 128) &&
           (cfg.AddrWidth > 0) &&
           (cfg.IdWidth > 0) &&
           (cfg.UserWidth > 0);
  endfunction

  /// Default config, so modules elaborate standalone (e.g. in a language server). Always override it.
  localparam axi_cfg_t AxiDefaultCfg = axi_cfg(.data_width(8));

  /// Config of the manager port of a `tl_to_axi`: the same data and address widths, an ID one bit
  /// wider than the source.
  function automatic axi_cfg_t tl_to_axi_cfg(input tl_pkg::tl_cfg_t cfg);
    return axi_cfg(.data_width(cfg.DataWidth), .addr_width(cfg.AddrWidth),
                   .id_width(cfg.MstWidth + 1));
  endfunction

  /// Config of the manager port of a `tl_from_axi`: the same data and address widths, messages of
  /// up to `max_size` (log2 bytes), a source per tag, atomics of up to 8 bytes and a beat with
  /// `atomics`, no hints.
  function automatic tl_pkg::tl_cfg_t tl_from_axi_cfg(
    input axi_cfg_t    cfg,
    input int unsigned max_size,
    input int unsigned num_tags,
    input bit          atomics
  );
    int unsigned lg_bus = $clog2(cfg.DataWidth);
    return tl_pkg::tl_uh_cfg(.data_width(cfg.DataWidth), .max_size(max_size),
                             .addr_width(cfg.AddrWidth),
                             .mst_width((num_tags > 1) ? $clog2(num_tags) : 1), .atomics(atomics),
                             .hints(1'b0), .atomic_size((lg_bus < 3) ? lg_bus : 3));
  endfunction

endpackage
