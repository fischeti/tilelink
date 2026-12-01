// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink atomics adapter, for a slave without atomics: an `ArithmeticData` or `LogicalData`
// becomes a Get, the operation, and a Put of the result, and the master gets the old value. Get,
// Put and Intent, bursts included, pass through unchanged. The manager port's config is
// `tl_pkg::tl_atomics_cfg(Cfg)`: the same link without atomics. On a link without atomics the
// module is wires.
//
// Atomics must fit one beat. A larger one never reaches the slave: its beats are taken and
// answered here with a denied, corrupt AccessAckData. The ALU is as wide as the largest atomic,
// `Cfg.AtomicSize`, at most a bus word: it takes the operand's slice of the word, and its result
// and the old value go out in every slice.
//
// An atomic is taken at once. Its Get waits until every earlier Put is answered, so a slave that
// reorders requests cannot apply one between the Get and the Put; later Puts wait with it. From the
// Get until the Put is answered, only Puts that overlap the atomic wait. Other messages pass in both
// directions, and a waiting Put holds back the messages behind it. So no write to the atomic's bytes
// reaches the slave between the Get and the Put, as long as this module is the slave's only way in.
// This module's own messages wait for the end of a burst. One atomic at a time: the next waits
// until the last is answered. A denied or corrupt Get skips the Put: the master gets the Get's
// `denied` and `corrupt`. A denied Put makes the response denied.
//
// For a TL-UL slave, a `tl_fragmenter` with `MaxSize = log2(DataWidth)` goes before this module, and
// Intents must be answered after it: TL-UL has no hints.

`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_atomics #(
  parameter  tl_pkg::tl_cfg_t Cfg    = tl_pkg::TlDefaultCfg,
  localparam tl_pkg::tl_cfg_t MstCfg = tl_pkg::tl_atomics_cfg(Cfg),
  // Both ports have the same widths.
  localparam type             req_t  = `TL_REQ_T(Cfg),
  localparam type             rsp_t  = `TL_RSP_T(Cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  /// Subordinate port, facing the master.
  input  req_t slv_req_i,
  output rsp_t slv_rsp_o,
  /// Manager port, facing the slave: no atomics. Split for Verilator, since `d_ready` follows the D
  /// message: whole, it would form a loop with a slave that answers in the cycle of the request.
  output req_t mst_req_o /* verilator split_var */ ,
  input  rsp_t mst_rsp_i
);
  import tl_pkg::*;
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  localparam type         chan_a_t = `TL_CHAN_A_T(Cfg);
  localparam int unsigned ByteW    = Cfg.DataWidth;
  localparam int unsigned NumSrc   = 2 ** Cfg.MstWidth;
  localparam int unsigned LgBus    = $clog2(ByteW);
  localparam int unsigned AluBytes = 1 << ((Cfg.AtomicSize < LgBus) ? Cfg.AtomicSize : LgBus);
  localparam int unsigned NumSlots = ByteW / AluBytes;
  typedef logic [8*AluBytes-1:0] alu_t;
  typedef logic [$clog2(NumSrc+1)-1:0] count_t;
  typedef logic [tl_beat_cnt_width(Cfg)-1:0] cnt_t;

  /// The naturally aligned regions of two requests overlap.
  function automatic logic overlaps(input chan_a_t a, input chan_a_t b);
    int unsigned s = (a.size > b.size) ? int'(a.size) : int'(b.size);
    return ((a.address ^ b.address) >> s) == '0;
  endfunction

  /// The ALU slice that holds an atomic at `address`.
  function automatic int unsigned slot(input addr_t address);
    return (int'(address) % ByteW) / AluBytes;
  endfunction

  /// The ALU slice of `data` for an atomic at `address`.
  function automatic alu_t pick(input data_t data, input addr_t address);
    return data[8*AluBytes*slot(address) +: 8*AluBytes];
  endfunction

  /// The atomic's result, from its operand `opnd` and the `old` value, both slices of the word. The
  /// operand sits in the byte lanes of its mask, which an atomic must give in full; the arithmetic
  /// works on it there. An add's carry out of the operand lands in a lane the Put's mask leaves out,
  /// and a signed compare is an unsigned one with the operand's sign bit flipped.
  function automatic alu_t compute(input chan_a_t a, input alu_t opnd, input alu_t old);
    logic [AluBytes-1:0] mask = a.mask[AluBytes*slot(a.address) +: AluBytes];
    alu_t lanes, top, x, y, flip;
    logic lt;
    for (int unsigned b = 0; b < AluBytes; b++) lanes[8*b +: 8] = {8{mask[b]}};
    if (a.opcode == LogicalData) begin
      unique case (logic_param_e'(a.param))
        LogicXor: return opnd ^ old;
        LogicOr: return opnd | old;
        LogicAnd: return opnd & old;
        default: return opnd; // swap
      endcase
    end
    top  = lanes & ~(lanes >> 1);
    x    = opnd & lanes;
    y    = old & lanes;
    flip = ((a.param == ArithMin) || (a.param == ArithMax)) ? top : '0;
    lt   = (x ^ flip) < (y ^ flip);
    unique case (arith_param_e'(a.param))
      ArithMin, ArithMinU: return lt ? x : y;
      ArithMax, ArithMaxU: return lt ? y : x;
      default: return x + y; // add
    endcase
  endfunction

  if (!Cfg.Atomics) begin : gen_wires
    assign mst_req_o = slv_req_i;
    assign slv_rsp_o = mst_rsp_i;
  end else begin : gen_atomics
    // Idle: pass messages through. Read: wait for earlier Puts, then the atomic's Get. Write: its Put.
    // Discard: take the rest of a multi-beat atomic. Respond: answer the master.
    typedef enum logic [2:0] {
      Idle,
      Read,
      Write,
      Discard,
      Respond
    } state_e;

    state_e  state_d, state_q;
    chan_a_t req_d, req_q;         // the atomic being handled, without its data
    alu_t    opnd_d, opnd_q;       // the atomic's operand
    logic    sent_d, sent_q;       // Read, Write: the request is sent
    alu_t    old_d, old_q;         // the Get's data
    logic    denied_d, denied_q;   // a request was denied, or the atomic is too large
    logic    corrupt_d, corrupt_q; // the Get's data is corrupt
    cnt_t    beat_d, beat_q;       // Discard: A beats taken. Respond: D beats sent.
    count_t  puts_d, puts_q;       // Puts sent and not yet answered

    logic atomic, take, one_beat, mst_busy, d_busy, mst_a_hs, mst_d_hs, slv_a_hs, slv_d_hs;
    logic rmw, put_held, own_a, pass_a, own_d, local_d;
    cnt_t req_beats_m1; // the atomic's response beats, minus one

    // An atomic is handled here, and taken in Idle. Its opcode only ever starts a message, so it
    // needs no burst tracking.
    assign atomic       = a_opcode_is_atomic(slv_req_i.a.opcode);
    assign take         = (state_q == Idle) && slv_req_i.a_valid && atomic;
    assign one_beat     = (int'(slv_req_i.a.size) <= $clog2(ByteW));
    assign mst_a_hs     = mst_req_o.a_valid && mst_rsp_i.a_ready;
    assign mst_d_hs     = mst_rsp_i.d_valid && mst_req_o.d_ready;
    assign slv_a_hs     = slv_req_i.a_valid && slv_rsp_o.a_ready;
    assign slv_d_hs     = slv_rsp_o.d_valid && slv_req_i.d_ready;
    // `rmw`: between taking a one-beat atomic and the answer to its Put. A Put from the master waits
    // until the Get is sent, then while it overlaps the atomic. A Put's later beats never wait: no
    // state change makes a Put wait once it has started.
    // `own_a`: this module sends its Get, once no Put is in flight, or its Put; both outside bursts.
    // `pass_a`: the master's message goes to the slave.
    assign rmw          = (state_q == Read) || (state_q == Write);
    assign put_held     = rmw &&
                          a_opcode_has_data(slv_req_i.a.opcode) &&
                          (((state_q == Read) && !sent_q) || overlaps(slv_req_i.a, req_q));
    assign own_a        = rmw && !sent_q && !mst_busy && ((state_q == Write) || (puts_q == '0));
    assign pass_a       = !atomic && !put_held && !own_a;
    // `own_d`: the slave answers this module's Get or Put; the master cannot use that source meanwhile.
    // `local_d`: this module answers the master, outside the slave's D bursts.
    assign own_d        = rmw && mst_rsp_i.d_valid && (mst_rsp_i.d.source == req_q.source);
    assign local_d      = (state_q == Respond) && !d_busy;
    assign req_beats_m1 = cnt_t'(tl_msg_beats(Cfg, 1'b1, int'(req_q.size)) - 1);

    // `mst_busy`: a request on the manager port is past its first beat.
    tl_burst_lock #(
      .Cfg  (Cfg),
      .sel_t(logic)
    ) i_mst_lock (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .hs_i      (mst_a_hs),
      .has_data_i(a_opcode_has_data(mst_req_o.a.opcode)),
      .size_i    (mst_req_o.a.size),
      .sel_i     (1'b0),
      .busy_o    (mst_busy),
      .sel_o     ()
    );

    // `d_busy`: a response on the manager port is past its first beat.
    tl_burst_lock #(
      .Cfg  (Cfg),
      .sel_t(logic)
    ) i_d_lock (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .hs_i      (mst_d_hs),
      .has_data_i(d_opcode_has_data(mst_rsp_i.d.opcode)),
      .size_i    (mst_rsp_i.d.size),
      .sel_i     (1'b0),
      .busy_o    (d_busy),
      .sel_o     ()
    );

    // ------------------------------------------------------------------------------------------------
    // Ports
    // ------------------------------------------------------------------------------------------------

    always_comb begin
      `TL_SET_A(mst_req_o.a, slv_req_i.a)
      mst_req_o.a_valid = slv_req_i.a_valid && pass_a;
      mst_req_o.d_ready = slv_req_i.d_ready;
      // An atomic is taken in Idle, and the rest of a large one in Discard.
      slv_rsp_o.a_ready = pass_a ? mst_rsp_i.a_ready :
                          (atomic && ((state_q == Idle) || (state_q == Discard)));
      `TL_SET_D(slv_rsp_o.d, mst_rsp_i.d)
      slv_rsp_o.d_valid = mst_rsp_i.d_valid;

      if (own_a) begin
        mst_req_o.a         = '0;
        mst_req_o.a.opcode  = (state_q == Read) ? Get : PutFullData;
        mst_req_o.a.size    = req_q.size;
        mst_req_o.a.source  = req_q.source;
        mst_req_o.a.address = req_q.address;
        mst_req_o.a.mask    = req_q.mask;
        if (state_q == Write) begin
          mst_req_o.a.data    = {NumSlots{compute(req_q, opnd_q, old_q)}};
          mst_req_o.a.corrupt = req_q.corrupt;
        end
        mst_req_o.a_valid = 1'b1;
      end
      if (own_d) begin
        mst_req_o.d_ready = 1'b1;
        slv_rsp_o.d_valid = 1'b0;
      end
      if (local_d) begin
        mst_req_o.d_ready   = 1'b0;
        slv_rsp_o.d         = '0;
        slv_rsp_o.d.opcode  = AccessAckData;
        slv_rsp_o.d.size    = req_q.size;
        slv_rsp_o.d.source  = req_q.source;
        slv_rsp_o.d.denied  = denied_q;
        slv_rsp_o.d.data    = {NumSlots{old_q}};
        // A denied data response must be corrupt (§4.4).
        slv_rsp_o.d.corrupt = denied_q || corrupt_q;
        slv_rsp_o.d_valid   = 1'b1;
      end
    end

    // ------------------------------------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------------------------------------

    always_comb begin
      state_d   = state_q;
      req_d     = req_q;
      opnd_d    = opnd_q;
      sent_d    = sent_q;
      old_d     = old_q;
      denied_d  = denied_q;
      corrupt_d = corrupt_q;
      beat_d    = beat_q;
      unique case (state_q)
        Idle: begin
          if (take) begin
            req_d      = slv_req_i.a;
            req_d.data = '0;
            opnd_d     = pick(slv_req_i.a.data, slv_req_i.a.address);
            old_d      = '0;
            denied_d   = 1'b0;
            corrupt_d  = 1'b0;
            beat_d     = '0;
            if (one_beat) begin
              state_d = Read;
            end else begin
              // Too large: deny it, after taking the rest of its beats.
              state_d  = Discard;
              denied_d = 1'b1;
            end
          end
        end
        Read, Write: begin
          if (own_a && mst_rsp_i.a_ready) sent_d = 1'b1;
          // The response may come in the cycle of the request (§4.2).
          if (own_d) begin
            sent_d   = 1'b0;
            denied_d = denied_q || mst_rsp_i.d.denied;
            if (state_q == Read) begin
              old_d     = pick(mst_rsp_i.d.data, req_q.address);
              corrupt_d = mst_rsp_i.d.corrupt;
              state_d   = (mst_rsp_i.d.denied || mst_rsp_i.d.corrupt) ? Respond : Write;
            end else begin
              state_d = Respond;
            end
          end
        end
        Discard: begin
          if (slv_a_hs) begin
            beat_d = beat_q + 1;
            if (beat_q + 1 == req_beats_m1) begin
              state_d = Respond;
              beat_d  = '0;
            end
          end
        end
        default: begin // Respond
          if (local_d && slv_d_hs) begin
            beat_d = beat_q + 1;
            if (beat_q == req_beats_m1) begin
              state_d = Idle;
              beat_d  = '0;
            end
          end
        end
      endcase
    end

    // A Put is counted on its first beat. Its AccessAck has no data, so it is one beat; on the
    // manager port only a Put gets one.
    always_comb begin
      puts_d = puts_q;
      if (mst_a_hs && !mst_busy && a_opcode_has_data(mst_req_o.a.opcode)) puts_d = puts_d + 1;
      if (mst_d_hs && (mst_rsp_i.d.opcode == AccessAck)) puts_d = puts_d - 1;
    end

    `CHL_FF(state_q, state_d, Idle)
    `CHL_FF(req_q, req_d, '0)
    `CHL_FF(opnd_q, opnd_d, '0)
    `CHL_FF(sent_q, sent_d, 1'b0)
    `CHL_FF(old_q, old_d, '0)
    `CHL_FF(denied_q, denied_d, 1'b0)
    `CHL_FF(corrupt_q, corrupt_d, 1'b0)
    `CHL_FF(beat_q, beat_d, '0)
    `CHL_FF(puts_q, puts_d, '0)
  end

endmodule
