// TileLink atomics adapter, for a slave without atomics or hints: an `ArithmeticData` or
// `LogicalData` becomes a Get, the operation, and a Put of the result, and the master gets the old
// value. An `Intent` is answered here with a HintAck. Get and Put, bursts included, pass through
// unchanged. The manager port's config is `tl_pkg::tl_atomics_cfg(Cfg)`: TL-UL without bursts,
// TL-UH without atomics and hints otherwise.
//
// Atomics must fit one beat. A larger one never reaches the slave: its beats are taken and
// answered here with a denied, corrupt AccessAckData.
//
// An atomic or Intent starts once every earlier request is answered, and the master's next message
// waits until it is done. So no other access reaches the slave between the Get and the Put, as long
// as this module is the slave's only way in. A denied or corrupt Get skips the Put: the master gets
// the Get's `denied` and `corrupt`. A denied Put makes the response denied.
//
// TL-UH to TL-UL: a `tl_fragmenter` with `MaxSize = log2(DataWidth)`, then this module.

`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_atomics #(
  parameter  tl_pkg::tl_cfg_t Cfg       = tl_pkg::TlDefaultCfg,
  localparam tl_pkg::tl_cfg_t MstCfg    = tl_pkg::tl_atomics_cfg(Cfg),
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
  /// Manager port, facing the slave: Get and Put only.
  output mst_req_t mst_req_o,
  input  mst_rsp_t mst_rsp_i
);
  import tl_pkg::*;
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  localparam type         chan_a_t = `TL_CHAN_A_T(Cfg);
  localparam int unsigned ByteW    = Cfg.DataWidth;
  localparam int unsigned NumSrc   = 2 ** Cfg.MstWidth;
  typedef logic [$clog2(NumSrc+1)-1:0] count_t;
  typedef logic [tl_beat_cnt_width(Cfg)-1:0] cnt_t;

  /// The atomic's result. The operand sits in the byte lanes its size and address select; for the
  /// arithmetic, both operands are shifted to the top of the word, so the sign bit is the word's
  /// and an add carries out of the top.
  function automatic data_t compute(input chan_a_t a, input data_t old);
    int unsigned off = int'(a.address) % ByteW;
    int unsigned n = 1 << a.size;
    int unsigned sh = (ByteW - off - n) * 8;
    data_t       lanes = '0;
    data_t       x, y, r;
    for (int unsigned b = 0; b < ByteW; b++) if ((b >= off) && (b < off + n)) lanes[8*b +: 8] = '1;
    if (a.opcode == LogicalData) begin
      unique case (logic_param_e'(a.param))
        LogicXor: return a.data ^ old;
        LogicOr: return a.data | old;
        LogicAnd: return a.data & old;
        default: return a.data; // swap
      endcase
    end
    x = (a.data & lanes) << sh;
    y = (old & lanes) << sh;
    unique case (arith_param_e'(a.param))
      ArithMin: r = ($signed(x) < $signed(y)) ? x : y;
      ArithMax: r = ($signed(x) > $signed(y)) ? x : y;
      ArithMinU: r = (x < y) ? x : y;
      ArithMaxU: r = (x > y) ? x : y;
      default: r = x + y; // add
    endcase
    return r >> sh;
  endfunction

  // Idle: pass messages through. Read: an atomic's Get. Write: its Put. Discard: take the rest of a
  // multi-beat atomic. Respond: answer the master.
  typedef enum logic [2:0] {
    Idle,
    Read,
    Write,
    Discard,
    Respond
  } state_e;

  state_e  state_d, state_q;
  chan_a_t req_d, req_q;             // the atomic or Intent being handled
  logic    sent_d, sent_q;           // Read, Write: the request is sent
  data_t   old_d, old_q;             // the Get's data
  logic    denied_d, denied_q;       // a request was denied, or the atomic is too large
  logic    corrupt_d, corrupt_q;     // the Get's data is corrupt
  cnt_t    beat_d, beat_q;           // Discard: A beats taken. Respond: D beats sent.
  count_t  in_flight_d, in_flight_q; // requests sent and not yet answered
  cnt_t    d_beat_d, d_beat_q;       // beat of the slave's response on D

  logic local_op, take, one_beat, mst_busy, mst_a_hs, mst_d_hs, slv_a_hs, slv_d_hs, d_last;
  cnt_t req_beats_m1; // the atomic's or Intent's response beats, minus one

  // An atomic or Intent is handled here; the master's beat is taken once nothing is in flight.
  // Their opcodes only ever start a message, so they need no burst tracking.
  assign local_op     = a_opcode_is_atomic(slv_req_i.a.opcode) || (slv_req_i.a.opcode == Intent);
  assign take         = (state_q == Idle) && slv_req_i.a_valid && local_op && (in_flight_q == '0);
  assign one_beat     = (int'(slv_req_i.a.size) <= $clog2(ByteW));
  assign mst_a_hs     = mst_req_o.a_valid && mst_rsp_i.a_ready;
  assign mst_d_hs     = mst_rsp_i.d_valid && mst_req_o.d_ready;
  assign slv_a_hs     = slv_req_i.a_valid && slv_rsp_o.a_ready;
  assign slv_d_hs     = slv_rsp_o.d_valid && slv_req_i.d_ready;
  assign d_last       = (d_beat_q ==
                         cnt_t'(tl_msg_beats(MstCfg, d_opcode_has_data(mst_rsp_i.d.opcode),
                                             int'(mst_rsp_i.d.size)) -
                                1));
  assign req_beats_m1 = cnt_t'(tl_msg_beats(Cfg, d_opcode_has_data(a_to_d_opcode(req_q.opcode)),
                                            int'(req_q.size)) -
                               1);

  // `mst_busy`: a request on the manager port is past its first beat.
  tl_burst_lock #(
    .Cfg  (MstCfg),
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

  // ------------------------------------------------------------------------------------------------
  // Ports
  // ------------------------------------------------------------------------------------------------

  always_comb begin
    `TL_SET_A(mst_req_o.a, slv_req_i.a)
    mst_req_o.a_valid = slv_req_i.a_valid && !local_op;
    mst_req_o.d_ready = slv_req_i.d_ready;
    slv_rsp_o.a_ready = local_op ? (in_flight_q == '0) : mst_rsp_i.a_ready;
    `TL_SET_D(slv_rsp_o.d, mst_rsp_i.d)
    slv_rsp_o.d_valid = mst_rsp_i.d_valid;

    if (state_q != Idle) begin
      // The master waits; the slave's responses are this module's.
      mst_req_o.a_valid   = 1'b0;
      mst_req_o.d_ready   = 1'b1;
      slv_rsp_o.a_ready   = 1'b0;
      slv_rsp_o.d_valid   = 1'b0;
      mst_req_o.a         = '0;
      mst_req_o.a.size    = req_q.size;
      mst_req_o.a.source  = req_q.source;
      mst_req_o.a.address = req_q.address;
      mst_req_o.a.mask    = req_q.mask;
    end
    unique case (state_q)
      Read: begin
        mst_req_o.a.opcode = Get;
        mst_req_o.a_valid  = !sent_q;
      end
      Write: begin
        mst_req_o.a.opcode  = PutFullData;
        mst_req_o.a.data    = compute(req_q, old_q);
        mst_req_o.a.corrupt = req_q.corrupt;
        mst_req_o.a_valid   = !sent_q;
      end
      Discard: slv_rsp_o.a_ready = 1'b1;
      Respond: begin
        slv_rsp_o.d         = '0;
        slv_rsp_o.d.opcode  = a_to_d_opcode(req_q.opcode);
        slv_rsp_o.d.size    = req_q.size;
        slv_rsp_o.d.source  = req_q.source;
        slv_rsp_o.d.denied  = denied_q;
        slv_rsp_o.d.data    = (req_q.opcode == Intent) ? '0 : old_q;
        // A denied data response must be corrupt (§4.4); a HintAck carries no data.
        slv_rsp_o.d.corrupt = (req_q.opcode != Intent) && (denied_q || corrupt_q);
        slv_rsp_o.d_valid   = 1'b1;
      end
      default: ;
    endcase
  end

  // ------------------------------------------------------------------------------------------------
  // State
  // ------------------------------------------------------------------------------------------------

  always_comb begin
    state_d   = state_q;
    req_d     = req_q;
    sent_d    = sent_q;
    old_d     = old_q;
    denied_d  = denied_q;
    corrupt_d = corrupt_q;
    beat_d    = beat_q;
    unique case (state_q)
      Idle: begin
        if (take) begin
          req_d     = slv_req_i.a;
          old_d     = '0;
          denied_d  = 1'b0;
          corrupt_d = 1'b0;
          beat_d    = '0;
          if (slv_req_i.a.opcode == Intent) begin
            state_d = Respond;
          end else if (one_beat) begin
            state_d = Read;
          end else begin
            // Too large: deny it, after taking the rest of its beats.
            state_d  = Discard;
            denied_d = 1'b1;
          end
        end
      end
      Read, Write: begin
        if (mst_a_hs) sent_d = 1'b1;
        // The response may come in the cycle of the request (§4.2).
        if (mst_d_hs) begin
          sent_d   = 1'b0;
          denied_d = denied_q || mst_rsp_i.d.denied;
          if (state_q == Read) begin
            old_d     = mst_rsp_i.d.data;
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
        if (slv_d_hs) begin
          beat_d = beat_q + 1;
          if (beat_q == req_beats_m1) begin
            state_d = Idle;
            beat_d  = '0;
          end
        end
      end
    endcase
  end

  always_comb begin
    in_flight_d = in_flight_q;
    if (mst_a_hs && !mst_busy) in_flight_d = in_flight_d + 1;
    if (mst_d_hs && d_last) in_flight_d = in_flight_d - 1;
  end

  always_comb begin
    d_beat_d = d_beat_q;
    if (mst_d_hs) d_beat_d = d_last ? '0 : d_beat_q + 1;
  end

  `CHL_FF(state_q, state_d, Idle)
  `CHL_FF(req_q, req_d, '0)
  `CHL_FF(sent_q, sent_d, 1'b0)
  `CHL_FF(old_q, old_d, '0)
  `CHL_FF(denied_q, denied_d, 1'b0)
  `CHL_FF(corrupt_q, corrupt_d, 1'b0)
  `CHL_FF(beat_q, beat_d, '0)
  `CHL_FF(in_flight_q, in_flight_d, '0)
  `CHL_FF(d_beat_q, d_beat_d, '0)

endmodule
