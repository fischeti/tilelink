// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink protocol checker for TL-UL and TL-UH. `Cfg` says what the link's master may send: the
// largest message, atomics and the largest atomic, hints. Struct-ported, so it can be bound onto a
// DUT.
//
// Unlike AXI, a sender may drop `valid` or change a beat before it is accepted (spec §4.1). The only
// stability rule is that control fields stay constant during a burst.
//
// In a formal harness, `AssumeMst` takes the master's rules (A channel, sources) as given, for a
// link into a DUT's subordinate port, and `AssumeSlv` the slave's rules (D channel), for a link
// from its manager port. A simulation reports a failing assumption like an assertion. Every rule is
// a boolean expression, checked at each rising clock edge.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module tl_assert #(
  parameter  tl_pkg::tl_cfg_t Cfg = tl_pkg::TlDefaultCfg,
  // 1: stop on the first violation with `$error`. 0: only log it and count it in `n_violations`.
  parameter  bit  Fatal     = 1'b1,
  // Formal: assume the master's rules instead of checking them.
  parameter  bit  AssumeMst = 1'b0,
  // Formal: assume the slave's rules instead of checking them.
  parameter  bit  AssumeSlv = 1'b0,
  localparam type req_t     = `TL_REQ_T(Cfg),
  localparam type rsp_t     = `TL_RSP_T(Cfg)
) (
  input logic clk_i,
  input logic rst_ni,
  input req_t tl_req_i,
  input rsp_t tl_rsp_i
);
  import tl_pkg::*;

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  typedef `TL_CHAN_A_T(Cfg) chan_a_t;
  typedef `TL_CHAN_D_T(Cfg) chan_d_t;
  // Beats left in a burst.
  typedef logic [tl_beat_cnt_width(Cfg)-1:0] cnt_t;

  localparam int unsigned ByteW  = Cfg.DataWidth;     // data bus width, in bytes
  localparam int unsigned NumSrc = 2 ** Cfg.MstWidth; // number of source IDs

  // Handshake wires (a_ready lives in rsp, d_ready lives in req).
  logic a_valid, a_ready, d_valid, d_ready, a_hs, d_hs;
  assign a_valid = tl_req_i.a_valid;
  assign a_ready = tl_rsp_i.a_ready;
  assign d_valid = tl_rsp_i.d_valid;
  assign d_ready = tl_req_i.d_ready;
  assign a_hs    = a_valid && a_ready;
  assign d_hs    = d_valid && d_ready;

  // Byte lanes used by an aligned access (§4.5). All ones if the access is at least a bus word.
  function automatic mask_t active_mask(input size_t size, input addr_t addr);
    mask_t       m;
    int unsigned n, off;
    n   = 1 << size;
    off = addr % ByteW;
    m   = '0;
    for (int unsigned b = 0; b < ByteW; b++) if ((b >= off) && (b < off + n)) m[b] = 1'b1;
    return m;
  endfunction

  // All failing rules report here.
  int unsigned n_violations;

  function automatic void violation(input string msg);
    n_violations++;
    if (Fatal) $error("[tl_assert] %s", msg);
    else $display("[tl_assert] %s", msg);
  endfunction

  // A rule: an assumption if `__assume`, else an assertion; checked out of reset unless `__always`.
  `define TLA_RULE(__assume, __name, __prop, __msg, __always = 1'b0)                           \
    if (__assume) begin : gen_``__name                                                         \
      __name: assume property (@(posedge clk_i) disable iff (!rst_ni && !(__always)) (__prop)) \
        else violation(__msg);                                                                 \
    end else begin : gen_``__name                                                              \
      __name: assert property (@(posedge clk_i) disable iff (!rst_ni && !(__always)) (__prop)) \
        else violation(__msg);                                                                 \
    end
  `define TLA_MST(__name, __prop, __msg, __always = 1'b0) \
    `TLA_RULE(AssumeMst, __name, __prop, __msg, __always)
  `define TLA_SLV(__name, __prop, __msg, __always = 1'b0) \
    `TLA_RULE(AssumeSlv, __name, __prop, __msg, __always)

  `CHL_STATIC_ASSERT(cfg, tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_pkg::tl_ul_cfg or tl_pkg::tl_uh_cfg")

  // ---- State ----

  // A burst is in progress while `*_left_q != 0`; its first beat is in `*_fbeat_q`.
  cnt_t    a_left_q, a_left_d, d_left_q, d_left_d;
  chan_a_t a_fbeat_q;
  chan_d_t d_fbeat_q;

  // Outstanding requests, one per source. A source is busy from request acceptance until its
  // response completes (§6.4). A response may arrive in the same cycle as its request (§4.2).
  typedef struct packed {
    logic      valid;
    a_opcode_e opcode;
    size_t     size;
  } track_t;
  track_t [NumSrc-1:0] track_q, track_d;

  source_t   a_src, d_src, d_done_src;
  cnt_t      a_beats_m1, d_beats_m1;
  logic      a_new, d_new, d_done;
  logic      outst, conc; // the response's request: accepted earlier, or in this cycle
  a_opcode_e exp_op;
  size_t     exp_size;

  assign a_src      = tl_req_i.a.source;
  assign d_src      = tl_rsp_i.d.source;
  assign a_beats_m1 = cnt_t'(tl_msg_beats(Cfg, a_opcode_has_data(tl_req_i.a.opcode),
                                          int'(tl_req_i.a.size)) -
                             1);
  assign d_beats_m1 = cnt_t'(tl_msg_beats(Cfg, d_opcode_has_data(tl_rsp_i.d.opcode),
                                          int'(tl_rsp_i.d.size)) -
                             1);
  assign a_new      = a_hs && (a_left_q == '0); // first A beat
  assign d_new      = d_hs && (d_left_q == '0); // first D beat
  assign d_done     = d_hs && (d_new ? (d_beats_m1 == '0) : (d_left_q == cnt_t'(1)));
  assign d_done_src = (d_left_q != '0) ? d_fbeat_q.source : d_src;
  assign outst      = track_q[d_src].valid;
  assign conc       = a_new && (a_src == d_src);
  assign exp_op     = outst ? track_q[d_src].opcode : tl_req_i.a.opcode;
  assign exp_size   = outst ? track_q[d_src].size : tl_req_i.a.size;

  always_comb begin
    a_left_d = a_left_q;
    d_left_d = d_left_q;
    track_d  = track_q;
    if (a_hs) a_left_d = a_new ? a_beats_m1 : (a_left_q - cnt_t'(1));
    if (d_hs) d_left_d = d_new ? d_beats_m1 : (d_left_q - cnt_t'(1));
    if (a_new) track_d[a_src] = '{valid: 1'b1, opcode: tl_req_i.a.opcode, size: tl_req_i.a.size};
    if (d_done) track_d[d_done_src].valid = 1'b0;
  end

  `CHL_FF(a_left_q, a_left_d, '0)
  `CHL_FF(d_left_q, d_left_d, '0)
  `CHL_FFL(a_fbeat_q, tl_req_i.a, a_new, '0)
  `CHL_FFL(d_fbeat_q, tl_rsp_i.d, d_new, '0)
  `CHL_FF(track_q, track_d, '0)

  // ---- Master: A channel. Every valid beat must be legal, accepted or not. ----

  `TLA_MST(a_opcode_legal_c, !a_valid || a_opcode_legal(tl_req_i.a.opcode, Cfg),
           "illegal A opcode, or an atomic or hint on a link without them")
  `TLA_MST(a_size_max, !a_valid || (int'(tl_req_i.a.size) <= Cfg.MaxSize),
           "A size exceeds the link's MaxSize")
  `TLA_MST(
      a_atomic_size, !(a_valid && a_opcode_is_atomic(tl_req_i.a.opcode)) ||
                         (int'(tl_req_i.a.size) <= Cfg.AtomicSize), "atomic size exceeds the link's AtomicSize"
  )
  `TLA_MST(a_addr_aligned, !a_valid || ((tl_req_i.a.address & ((1 << tl_req_i.a.size) - 1)) == 0),
           "A address is not aligned to a_size")
  `TLA_MST(
      a_mask_full, !(a_valid && (tl_req_i.a.opcode != PutPartialData)) ||
                       (tl_req_i.a.mask == active_mask(tl_req_i.a.size, tl_req_i.a.address)), "A mask is not the natural contiguous mask for size/address"
  )
  `TLA_MST(
      a_mask_partial, !(a_valid && (tl_req_i.a.opcode == PutPartialData)) ||
                          ((tl_req_i.a.mask & ~active_mask(tl_req_i.a.size, tl_req_i.a.address)) == '0), "PutPartialData mask selects inactive byte lanes"
  )
  `TLA_MST(a_corrupt_data_only,
           !(a_valid && !a_opcode_has_data(tl_req_i.a.opcode)) || !tl_req_i.a.corrupt,
           "A corrupt asserted on a non-data opcode")
  // Later burst beats must match the first beat's control fields.
  `TLA_MST(
      a_burst_const, !((a_left_q != '0) && a_valid) ||
                         ((tl_req_i.a.opcode == a_fbeat_q.opcode) && (tl_req_i.a.param == a_fbeat_q.param) &&
                          (tl_req_i.a.size == a_fbeat_q.size) && (tl_req_i.a.source == a_fbeat_q.source) &&
                          (tl_req_i.a.address == a_fbeat_q.address)), "A burst control signals changed before the burst completed"
  )
  `TLA_MST(src_unique, !a_new || !track_q[a_src].valid,
           $sformatf("A source %0d reused while a response is still outstanding", $sampled(a_src)))
  `TLA_MST(a_reset_valid_low, rst_ni || !a_valid, "a_valid high during reset", 1'b1)

  // ---- Slave: D channel ----

  `TLA_SLV(d_corrupt_data_only,
           !(d_valid && !d_opcode_has_data(tl_rsp_i.d.opcode)) || !tl_rsp_i.d.corrupt,
           "D corrupt asserted on a non-data opcode")
  `TLA_SLV(d_denied_implies_corrupt,
           !(d_valid && d_opcode_has_data(tl_rsp_i.d.opcode) && tl_rsp_i.d.denied) ||
               tl_rsp_i.d.corrupt, "a denied data response must mark its beats corrupt")
  `TLA_SLV(
      d_burst_const, !((d_left_q != '0) && d_valid) ||
                         ((tl_rsp_i.d.opcode == d_fbeat_q.opcode) && (tl_rsp_i.d.param == d_fbeat_q.param) &&
                          (tl_rsp_i.d.size == d_fbeat_q.size) && (tl_rsp_i.d.source == d_fbeat_q.source) &&
                          (tl_rsp_i.d.sink == d_fbeat_q.sink) && (tl_rsp_i.d.denied == d_fbeat_q.denied)), "D burst control signals changed before the burst completed"
  )
  // §4.2: a response may not be valid before its request. Checks `valid`, so it fires even while
  // `d_ready` is low.
  `TLA_SLV(
      d_resp_not_before_req, !(d_valid && (d_left_q == '0)) || track_q[d_src].valid ||
                                 (a_valid && (a_left_q == '0) && (a_src == d_src)), $sformatf("§4.2: D response for source %0d presented before its request",
                                                                                              $sampled(d_src))
  )
  `TLA_SLV(resp_has_req, !d_new || outst || conc,
           $sformatf("D response for source %0d with no matching (accepted) request",
                     $sampled(d_src)))
  `TLA_SLV(d_opcode_corresponds,
           !(d_new && (outst || conc)) || (tl_rsp_i.d.opcode == a_to_d_opcode(exp_op)),
           $sformatf("D opcode does not correspond to the request for source %0d",
                     $sampled(d_src)))
  `TLA_SLV(d_size_corresponds, !(d_new && (outst || conc)) || (tl_rsp_i.d.size == exp_size),
           $sformatf("D size does not echo the request size for source %0d", $sampled(d_src)))
  `TLA_SLV(d_reset_valid_low, rst_ni || !d_valid, "d_valid high during reset", 1'b1)

  `undef TLA_SLV
  `undef TLA_MST
  `undef TLA_RULE

endmodule
