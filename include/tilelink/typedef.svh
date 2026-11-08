// TileLink struct type macros.
//
// `TL_*_T(cfg)` expand to anonymous struct types, so a module can derive its port types from `cfg`.
// `TL_TYPEDEF_*` wrap them in named typedefs. Field widths are defined once, in the per-field macros.

// ---- per-field types ----
`define TL_SIZE_T(cfg)   logic [cfg.SizeWidth-1:0]
`define TL_SOURCE_T(cfg) logic [cfg.MstWidth-1:0]
`define TL_SINK_T(cfg)   logic [cfg.SlvWidth-1:0]
`define TL_ADDR_T(cfg)   logic [cfg.AddrWidth-1:0]
`define TL_MASK_T(cfg)   logic [cfg.DataWidth-1:0]
`define TL_DATA_T(cfg)   logic [cfg.DataWidth*8-1:0]

// ---- anonymous struct types ----
`define TL_CHAN_A_T(cfg) \
  struct packed { \
    tl_pkg::a_opcode_e opcode;  \
    logic [2:0]        param;   \
    `TL_SIZE_T(cfg)    size;    \
    `TL_SOURCE_T(cfg)  source;  \
    `TL_ADDR_T(cfg)    address; \
    `TL_MASK_T(cfg)    mask;    \
    `TL_DATA_T(cfg)    data;    \
    logic              corrupt; \
  }

`define TL_CHAN_D_T(cfg) \
  struct packed { \
    tl_pkg::d_opcode_e opcode;  \
    logic [1:0]        param;   \
    `TL_SIZE_T(cfg)    size;    \
    `TL_SOURCE_T(cfg)  source;  \
    `TL_SINK_T(cfg)    sink;    \
    logic              denied;  \
    `TL_DATA_T(cfg)    data;    \
    logic              corrupt; \
  }

`define TL_REQ_T(cfg) \
  struct packed { \
    `TL_CHAN_A_T(cfg) a;       \
    logic             a_valid; \
    logic             d_ready; \
  }

`define TL_RSP_T(cfg) \
  struct packed { \
    `TL_CHAN_D_T(cfg) d;       \
    logic             d_valid; \
    logic             a_ready; \
  }

// ---- named typedefs ----
// SV macros cannot drop the `_` separator for an empty prefix, so there are two forms:
//   `TL_TYPEDEF_FIELDS_T(tl, cfg)`  -> tl_addr_t, tl_size_t, ...
//   `TL_TYPEDEF_FIELDS_ANON_T(cfg)` -> addr_t, size_t, ...  (for DV classes)
`define __TL_TYPEDEF_FIELDS(pfx, cfg)     \
  typedef `TL_ADDR_T(cfg)   pfx``addr_t;   \
  typedef `TL_SIZE_T(cfg)   pfx``size_t;   \
  typedef `TL_SOURCE_T(cfg) pfx``source_t; \
  typedef `TL_SINK_T(cfg)   pfx``sink_t;   \
  typedef `TL_MASK_T(cfg)   pfx``mask_t;   \
  typedef `TL_DATA_T(cfg)   pfx``data_t;
`define TL_TYPEDEF_FIELDS_T(prefix, cfg) `__TL_TYPEDEF_FIELDS(prefix``_, cfg)
`define TL_TYPEDEF_FIELDS_ANON_T(cfg)    `__TL_TYPEDEF_FIELDS(, cfg)

`define TL_TYPEDEF_CHAN_A_T(prefix, cfg) typedef `TL_CHAN_A_T(cfg) prefix``_chan_a_t;
`define TL_TYPEDEF_CHAN_D_T(prefix, cfg) typedef `TL_CHAN_D_T(cfg) prefix``_chan_d_t;

`define TL_TYPEDEF_REQ_T(prefix, cfg) \
  typedef struct packed { \
    prefix``_chan_a_t a; \
    logic a_valid; \
    logic d_ready; \
  } prefix``_req_t;

`define TL_TYPEDEF_RSP_T(prefix, cfg) \
  typedef struct packed { \
    prefix``_chan_d_t d; \
    logic d_valid; \
    logic a_ready; \
  } prefix``_rsp_t;

`define TL_TYPEDEF_ALL(prefix, cfg) \
  `TL_TYPEDEF_FIELDS_T(prefix, cfg) \
  `TL_TYPEDEF_CHAN_A_T(prefix, cfg) \
  `TL_TYPEDEF_CHAN_D_T(prefix, cfg) \
  `TL_TYPEDEF_REQ_T(prefix, cfg) \
  `TL_TYPEDEF_RSP_T(prefix, cfg)
