// TileLink interface <-> struct assign macros.
//
// The synthesizable RTL is struct-ported (`req_t`/`rsp_t`, see typedef.svh); the DV layer prefers a
// TB-only `TileLink` interface (tl_intf.sv). These macros bridge the two so a struct-ported DUT or
// checker can sit on the same bus a class-based driver wiggles through the interface.
//
// Naming mirrors typedef.svh / the AXI library:
//   * `TL_ASSIGN_FROM_REQ (tl, req)`  drive interface A-channel + a_valid + d_ready *from* a req struct
//   * `TL_ASSIGN_TO_REQ   (req, tl)`  sample a req struct   *from* the interface (A + a_valid + d_ready)
//   * `TL_ASSIGN_FROM_RESP(tl, rsp)`  drive interface D-channel + d_valid + a_ready *from* a rsp struct
//   * `TL_ASSIGN_TO_RESP  (rsp, tl)`  sample a rsp struct   *from* the interface (D + d_valid + a_ready)
// `TL_SET_*` are the same maps without the `assign` keyword, for use inside procedural blocks.
//
// The interface carries the A/D payloads as *flat* signals (`a_opcode`, `d_size`, ...) while the
// structs nest them (`a.opcode`, `d.size`). Each primitive therefore takes both a base and a
// separator per side so the same field list serves interface (`_`) and struct (`.`) targets.

`ifndef TILELINK_ASSIGN_SVH_
`define TILELINK_ASSIGN_SVH_

// ---- payload field lists (the single source of truth) ----
`define __TL_A_PAYLOAD(__opt_as, __lhs, __lsep, __rhs, __rsep) \
  __opt_as __lhs``__lsep``opcode  = __rhs``__rsep``opcode;     \
  __opt_as __lhs``__lsep``param   = __rhs``__rsep``param;      \
  __opt_as __lhs``__lsep``size    = __rhs``__rsep``size;       \
  __opt_as __lhs``__lsep``source  = __rhs``__rsep``source;     \
  __opt_as __lhs``__lsep``address = __rhs``__rsep``address;    \
  __opt_as __lhs``__lsep``mask    = __rhs``__rsep``mask;       \
  __opt_as __lhs``__lsep``data    = __rhs``__rsep``data;       \
  __opt_as __lhs``__lsep``corrupt = __rhs``__rsep``corrupt;

`define __TL_D_PAYLOAD(__opt_as, __lhs, __lsep, __rhs, __rsep) \
  __opt_as __lhs``__lsep``opcode  = __rhs``__rsep``opcode;     \
  __opt_as __lhs``__lsep``param   = __rhs``__rsep``param;      \
  __opt_as __lhs``__lsep``size    = __rhs``__rsep``size;       \
  __opt_as __lhs``__lsep``source  = __rhs``__rsep``source;     \
  __opt_as __lhs``__lsep``sink    = __rhs``__rsep``sink;       \
  __opt_as __lhs``__lsep``denied  = __rhs``__rsep``denied;     \
  __opt_as __lhs``__lsep``data    = __rhs``__rsep``data;       \
  __opt_as __lhs``__lsep``corrupt = __rhs``__rsep``corrupt;

// ---- procedural (no `assign`) — for use inside always/initial/task ----
`define TL_SET_FROM_REQ(tl, req)          \
  `__TL_A_PAYLOAD(, tl.a, _, req.a, .)    \
  tl.a_valid = req.a_valid;               \
  tl.d_ready = req.d_ready;
`define TL_SET_TO_REQ(req, tl)            \
  `__TL_A_PAYLOAD(, req.a, ., tl.a, _)    \
  req.a_valid = tl.a_valid;               \
  req.d_ready = tl.d_ready;
`define TL_SET_FROM_RESP(tl, rsp)         \
  `__TL_D_PAYLOAD(, tl.d, _, rsp.d, .)    \
  tl.d_valid = rsp.d_valid;               \
  tl.a_ready = rsp.a_ready;
`define TL_SET_TO_RESP(rsp, tl)           \
  `__TL_D_PAYLOAD(, rsp.d, ., tl.d, _)    \
  rsp.d_valid = tl.d_valid;               \
  rsp.a_ready = tl.a_ready;

// ---- continuous assign — for use at module scope ----
`define TL_ASSIGN_FROM_REQ(tl, req)             \
  `__TL_A_PAYLOAD(assign, tl.a, _, req.a, .)    \
  assign tl.a_valid = req.a_valid;              \
  assign tl.d_ready = req.d_ready;
`define TL_ASSIGN_TO_REQ(req, tl)               \
  `__TL_A_PAYLOAD(assign, req.a, ., tl.a, _)    \
  assign req.a_valid = tl.a_valid;              \
  assign req.d_ready = tl.d_ready;
`define TL_ASSIGN_FROM_RESP(tl, rsp)            \
  `__TL_D_PAYLOAD(assign, tl.d, _, rsp.d, .)    \
  assign tl.d_valid = rsp.d_valid;              \
  assign tl.a_ready = rsp.a_ready;
`define TL_ASSIGN_TO_RESP(rsp, tl)              \
  `__TL_D_PAYLOAD(assign, rsp.d, ., tl.d, _)    \
  assign rsp.d_valid = tl.d_valid;              \
  assign rsp.a_ready = tl.a_ready;

`endif
