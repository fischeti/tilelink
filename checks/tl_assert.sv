// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink protocol checker for TL-UL and TL-UH. `Cfg` says what the link's master may send: the
// largest message, atomics and the largest atomic, hints. Struct-ported, so it can be bound onto a
// DUT.
//
// Unlike AXI, a sender may drop `valid` or change a beat before it is accepted (spec §4.1). The only
// stability rule is that control fields stay constant during a burst.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"

module tl_assert #(
  parameter  tl_pkg::tl_cfg_t Cfg = tl_pkg::TlDefaultCfg,
  // 1: stop on the first violation with `$error`. 0: only log it and count it in `n_violations`.
  parameter  bit  Fatal = 1'b1,
  localparam type req_t = `TL_REQ_T(Cfg),
  localparam type rsp_t = `TL_RSP_T(Cfg)
) (
  input logic clk_i,
  input logic rst_ni,
  input req_t tl_req_i,
  input rsp_t tl_rsp_i
);
  import tl_pkg::*;

  localparam int unsigned ByteW  = Cfg.DataWidth;     // data bus width, in bytes
  localparam int unsigned NumSrc = 2 ** Cfg.MstWidth; // number of source IDs

  // Handshake wires (a_ready lives in rsp, d_ready lives in req).
  wire a_valid = tl_req_i.a_valid;
  wire a_ready = tl_rsp_i.a_ready;
  wire d_valid = tl_rsp_i.d_valid;
  wire d_ready = tl_req_i.d_ready;
  wire a_hs = a_valid && a_ready;
  wire d_hs = d_valid && d_ready;

  // Byte lanes used by an aligned access (§4.5). All ones if the access is at least a bus word.
  function automatic logic [ByteW-1:0] active_mask(
    input logic [Cfg.SizeWidth-1:0] size,
    input logic [Cfg.AddrWidth-1:0] addr
  );
    logic [ByteW-1:0] m;
    int unsigned      n, off;
    n   = 1 << size;
    off = addr % ByteW;
    m   = '0;
    for (int unsigned b = 0; b < ByteW; b++) if ((b >= off) && (b < off + n)) m[b] = 1'b1;
    return m;
  endfunction

  // All failing checks report here.
  int unsigned n_violations;

  function automatic void violation(input string msg);
    n_violations++;
    if (Fatal) $error("[tl_assert] %s", msg);
    else $display("[tl_assert] %s", msg);
  endfunction

  `define TLA(__lbl, __prop, __msg)                                          \
    __lbl: assert property (@(posedge clk_i) disable iff (!rst_ni) (__prop)) \
      else violation(__msg);

  `CHL_STATIC_ASSERT(cfg, tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_pkg::tl_ul_cfg or tl_pkg::tl_uh_cfg")

  // A channel: every valid beat must be legal, accepted or not.
  `TLA(a_opcode_legal_c, a_valid |-> a_opcode_legal(tl_req_i.a.opcode, Cfg),
       "illegal A opcode, or an atomic or hint on a link without them")
  `TLA(a_size_max, a_valid |-> (int'(tl_req_i.a.size) <= Cfg.MaxSize),
       "A size exceeds the link's MaxSize")
  `TLA(a_atomic_size, (a_valid && a_opcode_is_atomic(tl_req_i.a.opcode)) |->
       (int'(tl_req_i.a.size) <= Cfg.AtomicSize), "atomic size exceeds the link's AtomicSize")
  `TLA(a_addr_aligned, a_valid |-> ((tl_req_i.a.address & ((1 << tl_req_i.a.size) - 1)) == 0),
       "A address is not aligned to a_size")
  `TLA(
      a_mask_full, (a_valid && (tl_req_i.a.opcode != PutPartialData)) |->
             (tl_req_i.a.mask == active_mask(tl_req_i.a.size, tl_req_i.a.address)), "A mask is not the natural contiguous mask for size/address"
  )
  `TLA(
      a_mask_partial, (a_valid && (tl_req_i.a.opcode == PutPartialData)) |->
             ((tl_req_i.a.mask & ~active_mask(tl_req_i.a.size, tl_req_i.a.address)) == '0), "PutPartialData mask selects inactive byte lanes"
  )
  `TLA(a_corrupt_data_only,
       (a_valid && !a_opcode_has_data(tl_req_i.a.opcode)) |-> !tl_req_i.a.corrupt,
       "A corrupt asserted on a non-data opcode")

  // D channel.
  `TLA(d_corrupt_data_only,
       (d_valid && !d_opcode_has_data(tl_rsp_i.d.opcode)) |-> !tl_rsp_i.d.corrupt,
       "D corrupt asserted on a non-data opcode")
  `TLA(
      d_denied_implies_corrupt,
      (d_valid && d_opcode_has_data(tl_rsp_i.d.opcode) && tl_rsp_i.d.denied) |-> tl_rsp_i.d.corrupt,
      "a denied data response must mark its beats corrupt"
  )

  `undef TLA

  // No valid during reset.
  a_reset_valid_low: assert property (@(posedge clk_i) !rst_ni |-> !a_valid)
    else violation("a_valid high during reset");
  d_reset_valid_low: assert property (@(posedge clk_i) !rst_ni |-> !d_valid)
    else violation("d_valid high during reset");

  localparam type chan_a_t = `TL_CHAN_A_T(Cfg);
  localparam type chan_d_t = `TL_CHAN_D_T(Cfg);

  // A burst is in progress while `*_left_q != 0`.
  int unsigned a_left_q;  // A beats left in the burst
  chan_a_t     a_fbeat_q; // first beat of the A burst

  int unsigned d_left_q;  // D beats left in the burst
  chan_d_t     d_fbeat_q; // first beat of the D burst

  // Later burst beats must match the first beat's control fields.
  a_burst_const: assert property (@(posedge clk_i) disable iff (!rst_ni)
    ((a_left_q != 0) && a_valid) |-> ((tl_req_i.a.opcode  == a_fbeat_q.opcode) &&
                                 (tl_req_i.a.param   == a_fbeat_q.param)  &&
                                 (tl_req_i.a.size    == a_fbeat_q.size)   &&
                                 (tl_req_i.a.source  == a_fbeat_q.source) &&
                                 (tl_req_i.a.address == a_fbeat_q.address)))
    else violation("A burst control signals changed before the burst completed");

  d_burst_const: assert property (@(posedge clk_i) disable iff (!rst_ni)
    ((d_left_q != 0) && d_valid) |-> ((tl_rsp_i.d.opcode == d_fbeat_q.opcode) &&
                                 (tl_rsp_i.d.param  == d_fbeat_q.param)  &&
                                 (tl_rsp_i.d.size   == d_fbeat_q.size)   &&
                                 (tl_rsp_i.d.source == d_fbeat_q.source) &&
                                 (tl_rsp_i.d.sink   == d_fbeat_q.sink)   &&
                                 (tl_rsp_i.d.denied == d_fbeat_q.denied)))
    else violation("D burst control signals changed before the burst completed");

  // Outstanding requests, one per source. A source is busy from request acceptance until its response
  // completes (§6.4). A response may arrive in the same cycle as its request (§4.2).
  typedef struct packed {
    logic      valid;
    a_opcode_e opcode;
    logic [Cfg.SizeWidth-1:0] size;
  } track_t;
  track_t track_q[NumSrc];

  // §4.2: a response may not be valid before its request. Checks `valid`, so it fires even while
  // `d_ready` is low.
  d_resp_not_before_req: assert property (@(posedge clk_i) disable iff (!rst_ni)
    (d_valid && (d_left_q == 0)) |-> track_q[tl_rsp_i.d.source].valid ||
      (a_valid && (a_left_q == 0) && (tl_req_i.a.source == tl_rsp_i.d.source)))
    else violation($sformatf("§4.2: D response for source %0d presented before its request",
                             tl_rsp_i.d.source));

  initial forever @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      for (int unsigned i = 0; i < NumSrc; i++) track_q[i] <= '0;
      a_left_q <= 0;
      d_left_q <= 0;
    end else begin
      automatic logic [Cfg.MstWidth-1:0] a_src = tl_req_i.a.source;
      automatic logic [Cfg.MstWidth-1:0] d_src = tl_rsp_i.d.source;
      automatic int unsigned             a_nb = tl_num_beats(a_opcode_has_data(tl_req_i.a.opcode),
                                                             int'(tl_req_i.a.size), ByteW);
      automatic int unsigned             d_nb = tl_num_beats(d_opcode_has_data(tl_rsp_i.d.opcode),
                                                             int'(tl_rsp_i.d.size), ByteW);
      automatic bit a_new = a_hs && (a_left_q == 0); // first A beat
      automatic bit d_new = d_hs && (d_left_q == 0); // first D beat
      automatic bit d_done = d_hs && ((d_new && (d_nb == 1)) || (d_left_q == 1));
      automatic logic [Cfg.MstWidth-1:0] d_done_src = (d_left_q != 0) ? d_fbeat_q.source : d_src;

      // A channel: count burst beats; on a first beat, check the source is free.
      if (a_hs) begin
        if (a_new) begin
          src_unique: assert (!track_q[a_src].valid)
            else violation($sformatf("A source %0d reused while a response is still outstanding",
                                     a_src));
          if (a_nb > 1) begin
            a_left_q  <= a_nb - 1;
            a_fbeat_q <= tl_req_i.a;
          end
        end else begin
          a_left_q <= a_left_q - 1;
        end
      end

      // D channel: count burst beats; on a first beat, check it matches a request.
      if (d_hs) begin
        if (d_new) begin
          // Matching request: accepted earlier (`outst`) or in this cycle (`conc`).
          automatic bit        outst = track_q[d_src].valid;
          automatic bit        conc = a_new && (a_src == d_src);
          automatic a_opcode_e exp_op = outst ? track_q[d_src].opcode : tl_req_i.a.opcode;
          automatic logic [Cfg.SizeWidth-1:0] exp_sz = outst ? track_q[d_src].size :
                                                       tl_req_i.a.size;
          resp_has_req: assert (outst || conc)
            else violation($sformatf(
                               "D response for source %0d with no matching (accepted) request",
                               d_src
                           ));
          if (outst || conc) begin
            d_opcode_corresponds: assert (tl_rsp_i.d.opcode == a_to_d_opcode(exp_op))
              else violation($sformatf("D opcode does not correspond to the request for source %0d",
                                       d_src));
            d_size_corresponds: assert (tl_rsp_i.d.size == exp_sz)
              else violation($sformatf("D size does not echo the request size for source %0d",
                                       d_src));
          end
          if (d_nb > 1) begin
            d_left_q  <= d_nb - 1;
            d_fbeat_q <= tl_rsp_i.d;
          end
        end else begin
          d_left_q <= d_left_q - 1;
        end
      end

      if (a_new) begin
        track_q[a_src].valid  <= 1'b1;
        track_q[a_src].opcode <= tl_req_i.a.opcode;
        track_q[a_src].size   <= tl_req_i.a.size;
      end
      if (d_done) begin
        track_q[d_done_src].valid <= 1'b0;
      end
    end
  end

endmodule
