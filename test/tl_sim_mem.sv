// TileLink behavioral golden memory slave (Layer 1, Phase 3). Struct-ported, so it can either stand
// in as a known-good reference slave for a struct-ported DUT, or sit on the DV `TileLink` interface
// bridged with the `TL_ASSIGN_*` macros. Byte-addressable backing store: a Get reads back exactly
// what a prior Put wrote, so a paired `tl_scoreboard` can predict every response.
//
// Opcode support (TL-UL / TL-UH):
//   * Get                          -> AccessAckData with the stored bytes (single- or multi-beat).
//   * PutFullData / PutPartialData -> writes the masked byte lanes, answers AccessAck.
//   * Intent                       -> HintAck, no memory effect.
//   * ArithmeticData / LogicalData -> answered `denied` (this model is a plain RAM; atomics are an
//                                     unsupported device capability). Data-integrity checking of
//                                     atomics is out of Phase-3 scope — they stay protocol-checked by
//                                     tl_assert.
// A memory op is never denied, so the golden model is fully predictable. One message at a time: all A
// beats are accepted (S_REQ) before any D beat is driven (S_RESP), mirroring the single-outstanding
// tl_rand_master.
//
// `inject_i` self-test hook: while high, corrupts (bitwise-inverts) the data of the *next* read
// response beat — once — so a paired scoreboard is proven to actually catch a data mismatch. Tie it
// low in normal use; a testbench raises it for one deliberate phase.

`include "tilelink/typedef.svh"
`include "common_cells/registers.svh"

module tl_sim_mem #(
  parameter  tl_pkg::tl_cfg_t cfg   = tl_pkg::TlDefaultCfg,
  localparam type             req_t = `TL_REQ_T(cfg),
  localparam type             rsp_t = `TL_RSP_T(cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic inject_i,  // self-test hook, see header; tie low in normal use
  input  req_t req_i,
  output rsp_t rsp_o
);
  import tl_pkg::*;
  `TL_TYPEDEF_FIELDS_ANON_T(cfg)
  localparam int unsigned ByteW = cfg.DataWidth;

  // Byte-addressable backing store; unwritten bytes read as zero.
  logic [7:0] mem [addr_t];
  function automatic logic [7:0] rd_byte(input addr_t a);
    return mem.exists(a) ? mem[a] : 8'h00;
  endfunction

  // One message at a time: accept all A beats (S_REQ), then drive all D beats (S_RESP).
  typedef enum logic {S_REQ, S_RESP} st_e;
  st_e         st_d,       st_q;
  a_opcode_e   op_d,       op_q;
  size_t       size_d,     size_q;
  source_t     src_d,      src_q;
  addr_t       base_d,     base_q;      // request address, truncated to the bus word
  logic        denied_d,   denied_q;    // memory op -> 0; atomic (unsupported) -> 1
  int unsigned anb_d,      anb_q;       // total A beats in the current message
  int unsigned a_cnt_d,    a_cnt_q;     // A beats accepted so far
  int unsigned dnb_d,      dnb_q;       // total D beats to send
  int unsigned d_cnt_d,    d_cnt_q;     // D beats sent so far
  logic        injected_d, injected_q;  // one-shot: the inject_i corruption has fired

  // Per-beat request fields: taken from the first A beat, held for the rest of the message so
  // multi-beat writes keep using the opening beat's opcode/size/base. `a_ack` is the A handshake.
  logic      a_first;
  a_opcode_e a_op;
  size_t     a_sz;
  addr_t     a_base;
  logic      a_ack;
  assign a_first = (a_cnt_q == 0);
  assign a_op    = a_first ? req_i.a.opcode : op_q;
  assign a_sz    = a_first ? req_i.a.size   : size_q;
  assign a_base  = a_first ? (req_i.a.address & ~addr_t'(ByteW-1)) : base_q;
  assign a_ack   = req_i.a_valid && rsp_o.a_ready;

  // Combinational response outputs.
  always_comb begin
    automatic d_opcode_e dop = a_to_d_opcode(op_q);
    rsp_o         = '0;
    rsp_o.a_ready = rst_ni && (st_q == S_REQ);
    if (rst_ni && (st_q == S_RESP)) begin
      rsp_o.d_valid   = 1'b1;
      rsp_o.d.opcode  = dop;
      rsp_o.d.size    = size_q;
      rsp_o.d.source  = src_q;
      rsp_o.d.denied  = denied_q;
      rsp_o.d.corrupt = denied_q && d_opcode_has_data(dop);
      if (d_opcode_has_data(dop) && !denied_q) begin
        automatic bit corrupt_beat = inject_i && !injected_q && (d_cnt_q == 0);
        for (int unsigned b = 0; b < ByteW; b++) begin
          automatic logic [7:0] v = rd_byte(base_q + d_cnt_q*ByteW + b);
          rsp_o.d.data[8*b +: 8] = corrupt_beat ? ~v : v;  // inject: invert first read beat
        end
      end
    end
  end

  // Next-state logic: latch the message header on its first A beat, count beats, and hand over
  // between accepting the request and driving the response.
  always_comb begin
    st_d       = st_q;
    op_d       = op_q;
    size_d     = size_q;
    src_d      = src_q;
    base_d     = base_q;
    denied_d   = denied_q;
    anb_d      = anb_q;
    a_cnt_d    = a_cnt_q;
    dnb_d      = dnb_q;
    d_cnt_d    = d_cnt_q;
    injected_d = injected_q;

    unique case (st_q)
      S_REQ: if (a_ack) begin
        automatic int unsigned anb = a_first ? tl_num_beats(a_opcode_has_data(a_op), int'(a_sz), ByteW)
                                             : anb_q;
        automatic d_opcode_e   dop = a_to_d_opcode(a_op);
        if (a_first) begin
          op_d   = a_op;
          size_d = a_sz;
          src_d  = req_i.a.source;
          base_d = a_base;
          anb_d  = anb;
        end
        if (a_cnt_q + 1 == anb) begin
          st_d     = S_RESP;
          a_cnt_d  = '0;
          d_cnt_d  = '0;
          denied_d = (a_op == ArithmeticData) || (a_op == LogicalData);  // unsupported by a plain RAM
          dnb_d    = tl_num_beats(d_opcode_has_data(dop), int'(a_sz), ByteW);
        end else begin
          a_cnt_d = a_cnt_q + 1;
        end
      end
      S_RESP: if (req_i.d_ready) begin
        if (inject_i && !injected_q && d_opcode_has_data(a_to_d_opcode(op_q)) && !denied_q && (d_cnt_q == 0)) begin
          injected_d = 1'b1;  // the corrupted first read beat was just accepted
        end
        if (d_cnt_q + 1 == dnb_q) begin
          st_d    = S_REQ;
          d_cnt_d = '0;
        end else begin
          d_cnt_d = d_cnt_q + 1;
        end
      end
      default: ;
    endcase
  end

  `FF(st_q,       st_d,       S_REQ)
  `FF(op_q,       op_d,       Get)
  `FF(size_q,     size_d,     '0)
  `FF(src_q,      src_d,      '0)
  `FF(base_q,     base_d,     '0)
  `FF(denied_q,   denied_d,   1'b0)
  `FF(anb_q,      anb_d,      '0)
  `FF(a_cnt_q,    a_cnt_d,    '0)
  `FF(dnb_q,      dnb_d,      '0)
  `FF(d_cnt_q,    d_cnt_d,    '0)
  `FF(injected_q, injected_d, 1'b0)

  // Commit write data (Put*): masked byte lanes at this beat's offset within the message. The
  // backing store is associative (dynamically sized) and cannot be an `FF` register, so it lives in
  // its own sequential block, separate from the FSM state above. The write is blocking because
  // IEEE 1800 6.21 forbids non-blocking assignment to a dynamically-sized variable; this block does
  // nothing else, so there is no blocking/non-blocking mixing to worry about.
  always_ff @(posedge clk_i) begin
    if (a_ack && ((a_op == PutFullData) || (a_op == PutPartialData))) begin
      for (int unsigned b = 0; b < ByteW; b++) begin
        if (req_i.a.mask[b]) mem[a_base + a_cnt_q*ByteW + b] = req_i.a.data[8*b +: 8];
      end
    end
  end
endmodule
