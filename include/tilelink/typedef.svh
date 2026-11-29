// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink struct type macros.
//
// `TL_*_T(Cfg)` expand to anonymous struct types, so a module can derive its port types from `Cfg`.
// `TL_TYPEDEF_*` wrap them in named typedefs. Field widths are defined once, in the per-field macros.

// ---- per-field types ----
`define TL_SIZE_T(Cfg)   logic [Cfg.SizeWidth-1:0]
`define TL_SOURCE_T(Cfg) logic [Cfg.MstWidth-1:0]
`define TL_SINK_T(Cfg)   logic [Cfg.SlvWidth-1:0]
`define TL_ADDR_T(Cfg)   logic [Cfg.AddrWidth-1:0]
`define TL_MASK_T(Cfg)   logic [Cfg.DataWidth-1:0]
`define TL_DATA_T(Cfg)   logic [Cfg.DataWidth*8-1:0]

// ---- anonymous struct types ----
`define TL_CHAN_A_T(Cfg)        \
  struct packed {               \
    tl_pkg::a_opcode_e opcode;  \
    logic [2:0]        param;   \
    `TL_SIZE_T(Cfg)    size;    \
    `TL_SOURCE_T(Cfg)  source;  \
    `TL_ADDR_T(Cfg)    address; \
    `TL_MASK_T(Cfg)    mask;    \
    `TL_DATA_T(Cfg)    data;    \
    logic              corrupt; \
  }

`define TL_CHAN_D_T(Cfg)        \
  struct packed {               \
    tl_pkg::d_opcode_e opcode;  \
    logic [1:0]        param;   \
    `TL_SIZE_T(Cfg)    size;    \
    `TL_SOURCE_T(Cfg)  source;  \
    `TL_SINK_T(Cfg)    sink;    \
    logic              denied;  \
    `TL_DATA_T(Cfg)    data;    \
    logic              corrupt; \
  }

`define TL_REQ_T(Cfg)          \
  struct packed {              \
    `TL_CHAN_A_T(Cfg) a;       \
    logic             a_valid; \
    logic             d_ready; \
  }

`define TL_RSP_T(Cfg)          \
  struct packed {              \
    `TL_CHAN_D_T(Cfg) d;       \
    logic             d_valid; \
    logic             a_ready; \
  }

// ---- named typedefs ----
// SV macros cannot drop the `_` separator for an empty prefix, so there are two forms:
//   `TL_TYPEDEF_FIELDS_T(tl, Cfg)`  -> tl_addr_t, tl_size_t, ...
//   `TL_TYPEDEF_FIELDS_ANON_T(Cfg)` -> addr_t, size_t, ...  (for DV classes)
`define __TL_TYPEDEF_FIELDS(pfx, Cfg)      \
  typedef `TL_ADDR_T(Cfg)   pfx``addr_t;   \
  typedef `TL_SIZE_T(Cfg)   pfx``size_t;   \
  typedef `TL_SOURCE_T(Cfg) pfx``source_t; \
  typedef `TL_SINK_T(Cfg)   pfx``sink_t;   \
  typedef `TL_MASK_T(Cfg)   pfx``mask_t;   \
  typedef `TL_DATA_T(Cfg)   pfx``data_t;
`define TL_TYPEDEF_FIELDS_T(prefix, Cfg) `__TL_TYPEDEF_FIELDS(prefix``_, Cfg)
`define TL_TYPEDEF_FIELDS_ANON_T(Cfg)    `__TL_TYPEDEF_FIELDS(, Cfg)

`define TL_TYPEDEF_CHAN_A_T(prefix, Cfg) typedef `TL_CHAN_A_T(Cfg) prefix``_chan_a_t;
`define TL_TYPEDEF_CHAN_D_T(prefix, Cfg) typedef `TL_CHAN_D_T(Cfg) prefix``_chan_d_t;

`define TL_TYPEDEF_REQ_T(prefix, Cfg) \
  typedef struct packed {             \
    prefix``_chan_a_t a;              \
    logic a_valid;                    \
    logic d_ready;                    \
  } prefix``_req_t;

`define TL_TYPEDEF_RSP_T(prefix, Cfg) \
  typedef struct packed {             \
    prefix``_chan_d_t d;              \
    logic d_valid;                    \
    logic a_ready;                    \
  } prefix``_rsp_t;

`define TL_TYPEDEF_ALL(prefix, Cfg) \
  `TL_TYPEDEF_FIELDS_T(prefix, Cfg) \
  `TL_TYPEDEF_CHAN_A_T(prefix, Cfg) \
  `TL_TYPEDEF_CHAN_D_T(prefix, Cfg) \
  `TL_TYPEDEF_REQ_T(prefix, Cfg)    \
  `TL_TYPEDEF_RSP_T(prefix, Cfg)
