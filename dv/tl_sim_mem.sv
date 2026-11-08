// Simulation memory slave (struct-ported). Handles one request at a time.
//
//   Get                         -> AccessAckData with the stored bytes (unwritten bytes read 0)
//   PutFullData, PutPartialData -> writes the masked bytes, AccessAck
//   Intent                      -> HintAck
//   ArithmeticData, LogicalData -> denied (not supported)
//
// `inject_i`: while high, inverts the data of the next read beat once, to test that a scoreboard
// catches it. Tie low in normal use.

`include "tilelink/typedef.svh"
`include "common_cells/registers.svh"

module tl_sim_mem #(
  parameter  tl_pkg::tl_cfg_t Cfg   = tl_pkg::TlDefaultCfg,
  localparam type             req_t = `TL_REQ_T(Cfg),
  localparam type             rsp_t = `TL_RSP_T(Cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic inject_i, // see header
  input  req_t req_i,
  output rsp_t rsp_o
);
  import tl_pkg::*;
  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  localparam int unsigned ByteW = Cfg.DataWidth;

  // Memory, one entry per byte.
  logic [7:0] mem[addr_t];
  function automatic logic [7:0] rd_byte(input addr_t a);
    return mem.exists(a) ? mem[a] : 8'h00;
  endfunction

  // S_REQ: accept all A beats. S_RESP: send all D beats.
  typedef enum logic {
    S_REQ,
    S_RESP
  } st_e;
  st_e         st_d, st_q;
  a_opcode_e   op_d, op_q;
  size_t       size_d, size_q;
  source_t     src_d, src_q;
  addr_t       base_d, base_q;         // request address, aligned to the bus word
  logic        denied_d, denied_q;     // set for atomics
  int unsigned anb_d, anb_q;           // A beats in the request
  int unsigned a_cnt_d, a_cnt_q;       // A beats accepted
  int unsigned dnb_d, dnb_q;           // D beats in the response
  int unsigned d_cnt_d, d_cnt_q;       // D beats sent
  logic        injected_d, injected_q; // `inject_i` has been used

  // Request fields: from the current beat if it is the first, else from the saved first beat.
  logic      a_first;
  a_opcode_e a_op;
  size_t     a_sz;
  addr_t     a_base;
  logic      a_ack;
  assign a_first = (a_cnt_q == 0);
  assign a_op    = a_first ? req_i.a.opcode : op_q;
  assign a_sz    = a_first ? req_i.a.size : size_q;
  assign a_base  = a_first ? (req_i.a.address & ~addr_t'(ByteW - 1)) : base_q;
  assign a_ack   = req_i.a_valid && rsp_o.a_ready;

  // Outputs.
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
          automatic logic [7:0] v = rd_byte(base_q + d_cnt_q * ByteW + b);
          rsp_o.d.data[8*b +: 8] = corrupt_beat ? ~v : v;
        end
      end
    end
  end

  // Next state.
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
        automatic int unsigned anb = a_first ? tl_num_beats(
                                         a_opcode_has_data(a_op), int'(a_sz), ByteW
                                     ) :
                                     anb_q;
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
          denied_d = (a_op == ArithmeticData) || (a_op == LogicalData);
          dnb_d    = tl_num_beats(d_opcode_has_data(dop), int'(a_sz), ByteW);
        end else begin
          a_cnt_d = a_cnt_q + 1;
        end
      end
      S_RESP: if (req_i.d_ready) begin
        if (inject_i &&
            !injected_q &&
            d_opcode_has_data(a_to_d_opcode(op_q)) &&
            !denied_q &&
            (d_cnt_q == 0)) begin
          injected_d = 1'b1;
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

  `FF(st_q, st_d, S_REQ)
  `FF(op_q, op_d, Get)
  `FF(size_q, size_d, '0)
  `FF(src_q, src_d, '0)
  `FF(base_q, base_d, '0)
  `FF(denied_q, denied_d, 1'b0)
  `FF(anb_q, anb_d, '0)
  `FF(a_cnt_q, a_cnt_d, '0)
  `FF(dnb_q, dnb_d, '0)
  `FF(d_cnt_q, d_cnt_d, '0)
  `FF(injected_q, injected_d, 1'b0)

  // Write Put data. Plain `always` with blocking assignment: IEEE 1800 §6.21 forbids non-blocking
  // assignment to an associative array.
  always @(posedge clk_i) begin
    if (a_ack && ((a_op == PutFullData) || (a_op == PutPartialData))) begin
      for (int unsigned b = 0; b < ByteW; b++) begin
        if (req_i.a.mask[b]) mem[a_base+a_cnt_q*ByteW+b] = req_i.a.data[8*b +: 8];
      end
    end
  end
endmodule
