// TileLink struct type helpers.
//
// Two flavours, sharing one source of truth for the field lists:
//   * `TL_CHAN_*_T(cfg)` / `TL_*_T(cfg)` expand to an *anonymous* packed struct type-expression,
//     usable anywhere a type is expected (port declarations, `localparam type`, ...). This lets a
//     module derive its port types from `cfg` alone — no redundant `req_t`/`rsp_t` parameters.
//   * `TL_TYPEDEF_*` wrap those into named typedefs for use in ordinary declarations.

// ---- anonymous type-expression macros (the primitives) ----
`define TL_CHAN_A_T(cfg) \
  struct packed { \
    tl_pkg::a_opcode_e          opcode;  \
    logic [2:0]                 param;   \
    logic [cfg.SizeWidth-1:0]   size;    \
    logic [cfg.MstWidth-1:0]    source;  \
    logic [cfg.AddrWidth-1:0]   address; \
    logic [cfg.DataWidth-1:0]   mask;    \
    logic [cfg.DataWidth*8-1:0] data;    \
    logic                       corrupt; \
  }

`define TL_CHAN_D_T(cfg) \
  struct packed { \
    tl_pkg::d_opcode_e          opcode;  \
    logic [1:0]                 param;   \
    logic [cfg.SizeWidth-1:0]   size;    \
    logic [cfg.MstWidth-1:0]    source;  \
    logic [cfg.SlvWidth-1:0]    sink;    \
    logic                       denied;  \
    logic [cfg.DataWidth*8-1:0] data;    \
    logic                       corrupt; \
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

// ---- named typedef wrappers (built on the primitives above) ----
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
  `TL_TYPEDEF_CHAN_A_T(prefix, cfg) \
  `TL_TYPEDEF_CHAN_D_T(prefix, cfg) \
  `TL_TYPEDEF_REQ_T(prefix, cfg) \
  `TL_TYPEDEF_RSP_T(prefix, cfg)
