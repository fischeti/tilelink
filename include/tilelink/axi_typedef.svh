// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// AXI4 struct type macros, from a `tl_axi_pkg::axi_cfg_t`.
//
// `TL_AXI_*_T(Cfg)` expand to anonymous struct types, `TL_AXI_TYPEDEF_*` wrap them in named
// typedefs, as `tilelink/typedef.svh` does for TileLink. Fields, their order and their widths are
// those of `pulp-platform/axi`'s `AXI_TYPEDEF_*`, so a struct of one assigns to the other.

`ifndef TILELINK_AXI_TYPEDEF_SVH_
`define TILELINK_AXI_TYPEDEF_SVH_

// ---- per-field types ----
`define TL_AXI_ID_T(Cfg)   logic [Cfg.IdWidth-1:0]
`define TL_AXI_ADDR_T(Cfg) logic [Cfg.AddrWidth-1:0]
`define TL_AXI_DATA_T(Cfg) logic [Cfg.DataWidth*8-1:0]
`define TL_AXI_STRB_T(Cfg) logic [Cfg.DataWidth-1:0]
`define TL_AXI_USER_T(Cfg) logic [Cfg.UserWidth-1:0]

// ---- anonymous struct types ----
`define TL_AXI_AW_CHAN_T(Cfg)       \
  struct packed {                   \
    `TL_AXI_ID_T(Cfg)       id;     \
    `TL_AXI_ADDR_T(Cfg)     addr;   \
    logic [7:0]             len;    \
    logic [2:0]             size;   \
    tl_axi_pkg::axi_burst_e burst;  \
    logic                   lock;   \
    logic [3:0]             cache;  \
    logic [2:0]             prot;   \
    logic [3:0]             qos;    \
    logic [3:0]             region; \
    logic [5:0]             atop;   \
    `TL_AXI_USER_T(Cfg)     user;   \
  }

`define TL_AXI_W_CHAN_T(Cfg)  \
  struct packed {             \
    `TL_AXI_DATA_T(Cfg) data; \
    `TL_AXI_STRB_T(Cfg) strb; \
    logic               last; \
    `TL_AXI_USER_T(Cfg) user; \
  }

`define TL_AXI_B_CHAN_T(Cfg)     \
  struct packed {                \
    `TL_AXI_ID_T(Cfg)      id;   \
    tl_axi_pkg::axi_resp_e resp; \
    `TL_AXI_USER_T(Cfg)    user; \
  }

`define TL_AXI_AR_CHAN_T(Cfg)       \
  struct packed {                   \
    `TL_AXI_ID_T(Cfg)       id;     \
    `TL_AXI_ADDR_T(Cfg)     addr;   \
    logic [7:0]             len;    \
    logic [2:0]             size;   \
    tl_axi_pkg::axi_burst_e burst;  \
    logic                   lock;   \
    logic [3:0]             cache;  \
    logic [2:0]             prot;   \
    logic [3:0]             qos;    \
    logic [3:0]             region; \
    `TL_AXI_USER_T(Cfg)     user;   \
  }

`define TL_AXI_R_CHAN_T(Cfg)     \
  struct packed {                \
    `TL_AXI_ID_T(Cfg)      id;   \
    `TL_AXI_DATA_T(Cfg)    data; \
    tl_axi_pkg::axi_resp_e resp; \
    logic                  last; \
    `TL_AXI_USER_T(Cfg)    user; \
  }

`define TL_AXI_REQ_T(Cfg)            \
  struct packed {                    \
    `TL_AXI_AW_CHAN_T(Cfg) aw;       \
    logic                  aw_valid; \
    `TL_AXI_W_CHAN_T(Cfg)  w;        \
    logic                  w_valid;  \
    logic                  b_ready;  \
    `TL_AXI_AR_CHAN_T(Cfg) ar;       \
    logic                  ar_valid; \
    logic                  r_ready;  \
  }

`define TL_AXI_RSP_T(Cfg)            \
  struct packed {                    \
    logic                  aw_ready; \
    logic                  ar_ready; \
    logic                  w_ready;  \
    logic                  b_valid;  \
    `TL_AXI_B_CHAN_T(Cfg)  b;        \
    logic                  r_valid;  \
    `TL_AXI_R_CHAN_T(Cfg)  r;        \
  }

// ---- named typedefs ----
// `TL_AXI_TYPEDEF_ALL(axi, Cfg)` -> axi_aw_chan_t, ..., axi_r_chan_t, axi_req_t, axi_rsp_t
`define TL_AXI_TYPEDEF_AW_CHAN_T(prefix, Cfg) typedef `TL_AXI_AW_CHAN_T(Cfg) prefix``_aw_chan_t;
`define TL_AXI_TYPEDEF_W_CHAN_T(prefix, Cfg) typedef `TL_AXI_W_CHAN_T(Cfg) prefix``_w_chan_t;
`define TL_AXI_TYPEDEF_B_CHAN_T(prefix, Cfg) typedef `TL_AXI_B_CHAN_T(Cfg) prefix``_b_chan_t;
`define TL_AXI_TYPEDEF_AR_CHAN_T(prefix, Cfg) typedef `TL_AXI_AR_CHAN_T(Cfg) prefix``_ar_chan_t;
`define TL_AXI_TYPEDEF_R_CHAN_T(prefix, Cfg) typedef `TL_AXI_R_CHAN_T(Cfg) prefix``_r_chan_t;

`define TL_AXI_TYPEDEF_REQ_T(prefix, Cfg) \
  typedef struct packed {                 \
    prefix``_aw_chan_t aw;                \
    logic aw_valid;                       \
    prefix``_w_chan_t w;                  \
    logic w_valid;                        \
    logic b_ready;                        \
    prefix``_ar_chan_t ar;                \
    logic ar_valid;                       \
    logic r_ready;                        \
  } prefix``_req_t;

`define TL_AXI_TYPEDEF_RSP_T(prefix, Cfg) \
  typedef struct packed {                 \
    logic aw_ready;                       \
    logic ar_ready;                       \
    logic w_ready;                        \
    logic b_valid;                        \
    prefix``_b_chan_t b;                  \
    logic r_valid;                        \
    prefix``_r_chan_t r;                  \
  } prefix``_rsp_t;

`define TL_AXI_TYPEDEF_ALL(prefix, Cfg)  \
  `TL_AXI_TYPEDEF_AW_CHAN_T(prefix, Cfg) \
  `TL_AXI_TYPEDEF_W_CHAN_T(prefix, Cfg)  \
  `TL_AXI_TYPEDEF_B_CHAN_T(prefix, Cfg)  \
  `TL_AXI_TYPEDEF_AR_CHAN_T(prefix, Cfg) \
  `TL_AXI_TYPEDEF_R_CHAN_T(prefix, Cfg)  \
  `TL_AXI_TYPEDEF_REQ_T(prefix, Cfg)     \
  `TL_AXI_TYPEDEF_RSP_T(prefix, Cfg)

`endif // TILELINK_AXI_TYPEDEF_SVH_
