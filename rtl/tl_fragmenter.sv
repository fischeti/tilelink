// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink fragmenter: splits each Get, Put and Intent larger than `MaxSize` (log2 bytes) into
// aligned fragments of `MaxSize`, and merges their responses into one. The manager port's config is
// `tl_pkg::tl_fragmenter_cfg(Cfg, MaxSize)`. Smaller messages pass through unchanged.
//
// Fragments keep the request's source, so only one is in flight at a time: each starts once the
// previous one is answered. A large message also waits until every earlier request is answered,
// so no other response can land between its fragments' responses. Fragment `k` of a message at
// `address` goes to `address + k * 2**MaxSize`.
//
// Responses: a Get's fragments send their data beats on as one burst of the original size, with the
// first beat's opcode, param and sink. A Put's or Intent's acks are merged: only the last
// fragment's goes on, denied if any fragment was. A Get is denied if its first fragment is; a later
// denied fragment marks its beats corrupt.
//
// Limitation: a split message is slow. Each fragment waits for the previous one's response, and a
// source stays outstanding through the cycle its response arrives (§6.4), so every fragment costs a
// full round trip plus a cycle. The fragmenter suits converting to a TL-UL or small-burst slave,
// not high bandwidth. Overlapping fragments would need a fragment index in the source and, for Gets,
// a buffer to put out-of-order responses back in order.
//
// Atomics are never split: an atomic's size is one operand, so fragments would compute something
// else or lose atomicity. One larger than `MaxSize` never reaches the slave: its beats are taken and
// answered here with a denied, corrupt AccessAckData. Smaller atomics pass through.
//
// `MaxSize` is at least one bus word and at most `Cfg.MaxSize`; equal to `Cfg.MaxSize`, the
// fragmenter is wires.

`include "tilelink/typedef.svh"
`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_fragmenter #(
  parameter  tl_pkg::tl_cfg_t Cfg       = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     MaxSize   = 2,
  localparam tl_pkg::tl_cfg_t MstCfg    = tl_pkg::tl_fragmenter_cfg(Cfg, MaxSize),
  localparam type             slv_req_t = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type             mst_req_t = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t = `TL_RSP_T(MstCfg)
) (
  input  logic     clk_i,
  input  logic     rst_ni,
  /// Subordinate port, facing the master.
  input  slv_req_t slv_req_i,
  output slv_rsp_t slv_rsp_o,
  /// Manager port, facing the slave. Messages are at most `MaxSize`.
  output mst_req_t mst_req_o,
  input  mst_rsp_t mst_rsp_i
);
  import tl_pkg::*;
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)

  localparam int unsigned LgBus = $clog2(Cfg.DataWidth);

  `CHL_STATIC_ASSERT(max_size, (MaxSize >= LgBus) && (MaxSize <= Cfg.MaxSize),
                     "MaxSize must be between log2(DataWidth) and Cfg.MaxSize")

  if (MaxSize >= Cfg.MaxSize) begin : gen_wires
    // Nothing is larger than `MaxSize`. Both configs have the same widths.
    assign mst_req_o = slv_req_i;
    assign slv_rsp_o = mst_rsp_i;
  end else begin : gen_fragment
    localparam int unsigned FragBytes = 2 ** MaxSize;
    localparam int unsigned NumSrc    = 2 ** Cfg.MstWidth;

    // A byte offset into the message being split, from 0 up to its size.
    typedef logic [Cfg.MaxSize:0] bytes_t;
    typedef logic [$clog2(NumSrc+1)-1:0] count_t;
    typedef logic [tl_beat_cnt_width(MstCfg)-1:0] beat_t;

    // Control fields of a message.
    typedef struct packed {
      a_opcode_e  op;
      logic [2:0] param;
      size_t      size;
      source_t    source;
      addr_t      address;
    } msg_t;

    // The message being split, or denied if it is an atomic. Sent and answered count its bytes:
    // for a denied atomic, those taken from the master and those answered here.
    msg_t   msg, msg_q;             // control fields: from the master's beat, then stored
    bytes_t msg_bytes;              // size in bytes
    logic   msg_put, msg_get;       // data on A (Put, atomic), data on D (Get)
    logic   msg_deny;               // an atomic larger than `MaxSize`
    bytes_t sent_d, sent_q;         // bytes sent on the manager port's A; 0 while none is split
    bytes_t answered_d, answered_q; // bytes answered on the master's D
    logic   denied_d, denied_q;     // Get: first fragment denied. Put, Intent: any fragment denied.

    // The manager port.
    count_t in_flight_d, in_flight_q; // requests sent and not yet answered
    beat_t  d_beat_d, d_beat_q;       // beat of the response on D

    logic slv_busy, slv_a_hs, slv_d_hs, mst_a_hs, mst_d_hs, msg_load, a_step;
    logic active, offer, split_a, split_d, frag_first, mst_first, a_open;
    logic d_last, d_drop, d_denied;

    // Control fields of a Get's first D beat, kept for the rest of its response.
    typedef struct packed {
      d_opcode_e  opcode;
      logic [1:0] param;
      sink_t      sink;
    } d_ctl_t;
    d_ctl_t d_ctl, d_ctl_q, d_ctl_out;
    logic   d_ctl_load;

    assign slv_a_hs = slv_req_i.a_valid && slv_rsp_o.a_ready;
    assign slv_d_hs = slv_rsp_o.d_valid && slv_req_i.d_ready;
    assign mst_a_hs = mst_req_o.a_valid && mst_rsp_i.a_ready;
    assign mst_d_hs = mst_rsp_i.d_valid && mst_req_o.d_ready;

    // `slv_busy`: the master's message is past its first beat.
    tl_burst_lock #(
      .Cfg  (Cfg),
      .sel_t(logic)
    ) i_slv_lock (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .hs_i      (slv_a_hs),
      .has_data_i(a_opcode_has_data(slv_req_i.a.opcode)),
      .size_i    (slv_req_i.a.size),
      .sel_i     (1'b0),
      .busy_o    (slv_busy),
      .sel_o     ()
    );

    // ----------------------------------------------------------------------------------------------
    // Which message
    // ----------------------------------------------------------------------------------------------

    // `active`: a message is being split. `offer`: the master offers the first beat of one larger
    // than `MaxSize`. `split_a`: A carries fragments. `split_d`: D carries their responses, from
    // when the first fragment may go, so nothing else is in flight.
    assign active = (sent_q != '0);
    assign offer = !active && slv_req_i.a_valid && !slv_busy && (int'(slv_req_i.a.size) > MaxSize);
    assign split_a = active || offer;
    assign split_d = active || (offer && (in_flight_q == '0));

    assign msg       = active ? msg_q :
                       '{
                           op:      slv_req_i.a.opcode,
                           param:   slv_req_i.a.param,
                           size:    slv_req_i.a.size,
                           source:  slv_req_i.a.source,
                           address: slv_req_i.a.address
                       };
    assign msg_put   = a_opcode_has_data(msg.op);
    assign msg_get   = (msg.op == Get);
    assign msg_deny  = a_opcode_is_atomic(msg.op);
    // Sizes above `Cfg.MaxSize` are illegal; clamp them to keep the shift in range.
    assign msg_bytes = bytes_t'(1) <<
                       ((int'(msg.size) > Cfg.MaxSize) ? Cfg.MaxSize : int'(msg.size));

    assign msg_load = offer && slv_a_hs;
    `CHL_FFL(msg_q, msg, msg_load, '0)

    // ----------------------------------------------------------------------------------------------
    // A
    // ----------------------------------------------------------------------------------------------

    // A fragment's first beat waits until nothing is in flight: for the first fragment, the
    // master's earlier requests; for the others, the previous fragment, which has the same source.
    assign frag_first = ((sent_q & bytes_t'(FragBytes - 1)) == '0);
    assign a_open     = !frag_first || (in_flight_q == '0);
    // The first beat of a request on the manager port: a fragment's, or a passed-on message's.
    assign mst_first  = split_a ? frag_first : !slv_busy;

    always_comb begin
      mst_req_o.a       = slv_req_i.a;
      mst_req_o.a_valid = slv_req_i.a_valid;
      slv_rsp_o.a_ready = mst_rsp_i.a_ready;
      if (split_a) begin
        mst_req_o.a.size    = size_t'(MaxSize);
        mst_req_o.a.address = msg.address + addr_t'(sent_q & ~bytes_t'(FragBytes - 1));
        if (msg_deny) begin
          // Taken from the master, never sent on. Its D beats may lag behind; once its A beats are
          // all taken, the master's next message waits.
          mst_req_o.a_valid = 1'b0;
          slv_rsp_o.a_ready = a_open && (sent_q != msg_bytes);
        end else if (msg_put || offer) begin
          // A Put's beats, and the first fragment of a Get or Intent, are the master's.
          mst_req_o.a_valid = slv_req_i.a_valid && a_open;
          slv_rsp_o.a_ready = mst_rsp_i.a_ready && a_open;
        end else begin
          // The other fragments of a Get or Intent come from the stored message.
          mst_req_o.a.opcode  = msg_q.op;
          mst_req_o.a.param   = msg_q.param;
          mst_req_o.a.source  = msg_q.source;
          mst_req_o.a.mask    = '1;
          mst_req_o.a.data    = '0;
          mst_req_o.a.corrupt = 1'b0;
          mst_req_o.a_valid   = a_open;
          slv_rsp_o.a_ready   = 1'b0;
        end
      end
      mst_req_o.d_ready = slv_req_i.d_ready || d_drop;
    end

    // ----------------------------------------------------------------------------------------------
    // D
    // ----------------------------------------------------------------------------------------------

    assign d_last   = (d_beat_q ==
                       beat_t'(tl_msg_beats(MstCfg, d_opcode_has_data(mst_rsp_i.d.opcode),
                                            int'(mst_rsp_i.d.size)) -
                               1));
    // A Put's or Intent's acks before the last fragment's are taken here, not passed on.
    assign d_drop   = split_d && !msg_get && !msg_deny && (answered_q + FragBytes != msg_bytes);
    // A Get keeps its first fragment's `denied`; a Put or Intent is denied if any fragment is.
    assign d_denied = msg_get ? ((answered_q == '0) ? mst_rsp_i.d.denied : denied_q) :
                      (denied_q || mst_rsp_i.d.denied);

    always_comb begin
      slv_rsp_o.d       = mst_rsp_i.d;
      slv_rsp_o.d_valid = mst_rsp_i.d_valid && !d_drop;
      if (split_d && msg_deny) begin
        // The denied atomic's response, from its first beat on, until all of it is sent.
        slv_rsp_o.d         = '0;
        slv_rsp_o.d.opcode  = AccessAckData;
        slv_rsp_o.d.size    = msg.size;
        slv_rsp_o.d.source  = msg.source;
        slv_rsp_o.d.denied  = 1'b1;
        slv_rsp_o.d.corrupt = 1'b1;
        slv_rsp_o.d_valid   = active && (answered_q != msg_bytes);
      end else if (split_d) begin
        slv_rsp_o.d.opcode  = d_ctl_out.opcode;
        slv_rsp_o.d.param   = d_ctl_out.param;
        slv_rsp_o.d.sink    = d_ctl_out.sink;
        slv_rsp_o.d.size    = msg.size;
        slv_rsp_o.d.denied  = d_denied;
        // A denied data beat must be corrupt (§4.4); an ack carries no `corrupt`.
        slv_rsp_o.d.corrupt = d_opcode_has_data(d_ctl_out.opcode) &&
                              (mst_rsp_i.d.corrupt || mst_rsp_i.d.denied || d_denied);
      end
    end

    // ----------------------------------------------------------------------------------------------
    // Counters
    // ----------------------------------------------------------------------------------------------

    assign a_step = split_a && (msg_deny ? slv_a_hs : mst_a_hs);

    always_comb begin
      sent_d     = sent_q;
      answered_d = answered_q;
      denied_d   = denied_q;
      // A Put or denied atomic moves a beat at a time on A, a Get or Intent a fragment. On D, a
      // Get's response or a denied atomic's moves a beat at a time, a Put's or Intent's a fragment.
      if (a_step) sent_d = sent_q + (msg_put ? Cfg.DataWidth : FragBytes);
      if (msg_deny && split_d && slv_d_hs) begin
        answered_d = answered_q + Cfg.DataWidth;
      end else if (split_d && mst_d_hs) begin
        answered_d = answered_q + (msg_get ? Cfg.DataWidth : FragBytes);
        denied_d   = d_denied;
      end
      // Done once all of it is sent and answered, in either order.
      if ((sent_d == msg_bytes) && (answered_d == msg_bytes)) begin
        sent_d     = '0;
        answered_d = '0;
        denied_d   = 1'b0;
      end
    end

    always_comb begin
      in_flight_d = in_flight_q;
      if (mst_a_hs && mst_first) in_flight_d = in_flight_d + 1;
      if (mst_d_hs && d_last) in_flight_d = in_flight_d - 1;
    end

    assign d_ctl = '{opcode: mst_rsp_i.d.opcode, param: mst_rsp_i.d.param, sink: mst_rsp_i.d.sink};
    assign d_ctl_load = split_d && msg_get && mst_d_hs && (answered_q == '0);
    // One response: a Get's later fragments' beats carry its first beat's control fields.
    assign d_ctl_out  = (msg_get && (answered_q != '0)) ? d_ctl_q : d_ctl;

    always_comb begin
      d_beat_d = d_beat_q;
      if (mst_d_hs) d_beat_d = d_last ? '0 : d_beat_q + 1;
    end

    `CHL_FFL(d_ctl_q, d_ctl, d_ctl_load, '0)
    `CHL_FF(sent_q, sent_d, '0)
    `CHL_FF(answered_q, answered_d, '0)
    `CHL_FF(denied_q, denied_d, 1'b0)
    `CHL_FF(in_flight_q, in_flight_d, '0)
    `CHL_FF(d_beat_q, d_beat_d, '0)
  end

endmodule
