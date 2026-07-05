`define TL_TYPEDEF_CHAN_A_T(prefix, cfg) \
  typedef struct packed { \
    tl_pkg::a_opcode_e opcode; \
    logic [2:0] param; \
    logic [cfg.SizeWidth-1:0] size; \
    logic [cfg.MstWidth-1:0] source; \
    logic [cfg.AddrWidth-1:0] address; \
    logic [cfg.DataWidth-1:0] mask; \
    logic [cfg.DataWidth*8-1:0] data; \
    logic corrupt; \
  } prefix``_chan_a_t;

`define TL_TYPEDEF_CHAN_D_T(prefix, cfg) \
  typedef struct packed { \
    tl_pkg::d_opcode_e opcode; \
    logic [1:0] param; \
    logic [cfg.SizeWidth-1:0] size; \
    logic [cfg.MstWidth-1:0] source; \
    logic [cfg.SlvWidth-1:0] sink; \
    logic denied; \
    logic [cfg.DataWidth*8-1:0] data; \
    logic corrupt; \
  } prefix``_chan_d_t;

`define TL_UL_TYPEDEF_REQ_T(prefix, cfg) \
  typedef struct packed { \
    prefix``_chan_a_t a; \
    logic a_valid; \
    logic d_ready; \
  } prefix``_req_t;

`define TL_UL_TYPEDEF_RSP_T(prefix, cfg) \
  typedef struct packed { \
    prefix``_chan_d_t d; \
    logic d_valid; \
    logic a_ready; \
  } prefix``_rsp_t;
