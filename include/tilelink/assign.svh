// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Assign macros.
//
// Between channel structs of two configs, field by field, so a field of another width (e.g.
// `source` across `tl_mux`) is resized. Inside procedural blocks; set a field again after the
// macro to change it. Where both sides have the same config, assign the struct itself.
//
//   `TL_SET_A(lhs, rhs)`   A channel struct <- A channel struct
//   `TL_SET_D(lhs, rhs)`   D channel struct <- D channel struct
//
// Between the TB-only `tl_if` interface and the `req_t`/`rsp_t` structs:
//
//   `TL_ASSIGN_FROM_REQ (tl, req)`   interface <- req struct
//   `TL_ASSIGN_TO_REQ   (req, tl)`   req struct <- interface
//   `TL_ASSIGN_FROM_RESP(tl, rsp)`   interface <- rsp struct
//   `TL_ASSIGN_TO_RESP  (rsp, tl)`   rsp struct <- interface
// `TL_SET_*` do the same inside procedural blocks.
//
// The interface uses flat names (`a_opcode`), the structs nested ones (`a.opcode`), so the field
// lists take a separator per side.

`ifndef TILELINK_ASSIGN_SVH_
`define TILELINK_ASSIGN_SVH_

// ---- payload field lists ----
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

// ---- channel structs ----
`define TL_SET_A(lhs, rhs) `__TL_A_PAYLOAD(, lhs, ., rhs, .)
`define TL_SET_D(lhs, rhs) `__TL_D_PAYLOAD(, lhs, ., rhs, .)

// ---- interface, procedural ----
`define TL_SET_FROM_REQ(tl, req)       \
  `__TL_A_PAYLOAD(, tl.a, _, req.a, .) \
  tl.a_valid = req.a_valid;            \
  tl.d_ready = req.d_ready;
`define TL_SET_TO_REQ(req, tl)         \
  `__TL_A_PAYLOAD(, req.a, ., tl.a, _) \
  req.a_valid = tl.a_valid;            \
  req.d_ready = tl.d_ready;
`define TL_SET_FROM_RESP(tl, rsp)      \
  `__TL_D_PAYLOAD(, tl.d, _, rsp.d, .) \
  tl.d_valid = rsp.d_valid;            \
  tl.a_ready = rsp.a_ready;
`define TL_SET_TO_RESP(rsp, tl)        \
  `__TL_D_PAYLOAD(, rsp.d, ., tl.d, _) \
  rsp.d_valid = tl.d_valid;            \
  rsp.a_ready = tl.a_ready;

// ---- interface, continuous assign ----
`define TL_ASSIGN_FROM_REQ(tl, req)          \
  `__TL_A_PAYLOAD(assign, tl.a, _, req.a, .) \
  assign tl.a_valid = req.a_valid;           \
  assign tl.d_ready = req.d_ready;
`define TL_ASSIGN_TO_REQ(req, tl)            \
  `__TL_A_PAYLOAD(assign, req.a, ., tl.a, _) \
  assign req.a_valid = tl.a_valid;           \
  assign req.d_ready = tl.d_ready;
`define TL_ASSIGN_FROM_RESP(tl, rsp)         \
  `__TL_D_PAYLOAD(assign, tl.d, _, rsp.d, .) \
  assign tl.d_valid = rsp.d_valid;           \
  assign tl.a_ready = rsp.a_ready;
`define TL_ASSIGN_TO_RESP(rsp, tl)           \
  `__TL_D_PAYLOAD(assign, rsp.d, ., tl.d, _) \
  assign rsp.d_valid = tl.d_valid;           \
  assign rsp.a_ready = tl.a_ready;

`endif // TILELINK_ASSIGN_SVH_
