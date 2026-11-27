// TileLink atomics adapter, for a slave without atomics or hints: an `ArithmeticData` or
// `LogicalData` becomes a Get, the operation, and a Put of the result, and the master gets the old
// value. An `Intent` is answered here with a HintAck. Get and Put pass through unchanged. The
// manager port's config is `tl_pkg::tl_atomics_cfg(Cfg)`, TL-UL.
//
// Every message is one beat: `Cfg` has no bursts. In front of a TL-UH master, put a `tl_fragmenter`
// with `MaxSize = log2(DataWidth)` before this module.
//
// An atomic or Intent starts once every earlier request is answered, and the master's next message
// waits until it is done. So no other access reaches the slave between the Get and the Put, as long
// as this module is the slave's only way in. A denied or corrupt Get skips the Put: the master gets
// the Get's `denied` and `corrupt`. A denied Put makes the response denied.

`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_atomics #(
  parameter tl_pkg::tl_cfg_t Cfg = tl_pkg::tl_uh_cfg(.data_width(4), .size_width(2), .max_size(2)),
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
  `CHL_STATIC_ASSERT(single_beat, !tl_pkg::tl_has_bursts(Cfg),
                     "Cfg must have no bursts; put a tl_fragmenter in front")

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  localparam type         chan_a_t = `TL_CHAN_A_T(Cfg);
  localparam int unsigned ByteW    = Cfg.DataWidth;
  localparam int unsigned NumSrc   = 2 ** Cfg.MstWidth;
  typedef logic [$clog2(NumSrc+1)-1:0] count_t;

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

  // Idle: pass messages through. Read: the Get of an atomic. Write: its Put. Respond: answer the
  // master.
  typedef enum logic [1:0] {
    Idle,
    Read,
    Write,
    Respond
  } state_e;

  state_e  state_d, state_q;
  chan_a_t req_d, req_q;             // the atomic or Intent being handled
  logic    sent_d, sent_q;           // Read, Write: the request is sent
  data_t   old_d, old_q;             // the Get's data
  logic    denied_d, denied_q;       // a request was denied
  logic    corrupt_d, corrupt_q;     // the Get's data is corrupt
  count_t  in_flight_d, in_flight_q; // requests sent and not yet answered

  logic local_op, take, mst_a_hs, mst_d_hs;

  // An atomic or Intent is handled here; the master's beat is taken once nothing is in flight.
  assign local_op = a_opcode_is_atomic(slv_req_i.a.opcode) || (slv_req_i.a.opcode == Intent);
  assign take     = (state_q == Idle) && slv_req_i.a_valid && local_op && (in_flight_q == '0);
  assign mst_a_hs = mst_req_o.a_valid && mst_rsp_i.a_ready;
  assign mst_d_hs = mst_rsp_i.d_valid && mst_req_o.d_ready;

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
    unique case (state_q)
      Idle: begin
        if (take) begin
          state_d   = (slv_req_i.a.opcode == Intent) ? Respond : Read;
          req_d     = slv_req_i.a;
          old_d     = '0;
          denied_d  = 1'b0;
          corrupt_d = 1'b0;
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
      default: begin // Respond
        if (slv_req_i.d_ready) state_d = Idle;
      end
    endcase
  end

  always_comb begin
    in_flight_d = in_flight_q;
    if (mst_a_hs) in_flight_d = in_flight_d + 1;
    if (mst_d_hs) in_flight_d = in_flight_d - 1;
  end

  `CHL_FF(state_q, state_d, Idle)
  `CHL_FF(req_q, req_d, '0)
  `CHL_FF(sent_q, sent_d, 1'b0)
  `CHL_FF(old_q, old_d, '0)
  `CHL_FF(denied_q, denied_d, 1'b0)
  `CHL_FF(corrupt_q, corrupt_d, 1'b0)
  `CHL_FF(in_flight_q, in_flight_d, '0)

endmodule
