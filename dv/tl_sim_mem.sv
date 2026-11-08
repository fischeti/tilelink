// Simulation memory slave (struct-ported). Holds up to `MaxOutstanding` requests and answers them in
// order or, with `OutOfOrder`, in random order. `MaxStall` adds a random delay before each response,
// so that requests pile up.
//
//   Get                         -> AccessAckData with the stored bytes (unwritten bytes read 0)
//   PutFullData, PutPartialData -> writes the masked bytes, AccessAck
//   Intent                      -> HintAck
//   ArithmeticData, LogicalData -> denied (not supported)
//
// Writes take effect as their beats are accepted. Reads take the data when their beat is first
// presented.
//
// `inject_i`: while high, inverts the data of the next read beat once, to test that a scoreboard
// catches it. Tie low in normal use.

`include "tilelink/typedef.svh"

module tl_sim_mem #(
  parameter  tl_pkg::tl_cfg_t Cfg            = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     MaxOutstanding = 1, // requests held at once
  parameter  bit          OutOfOrder = 0,         // answer held requests in random order
  parameter  int unsigned MaxStall   = 0,         // max random cycles before each response
  localparam type         req_t      = `TL_REQ_T(Cfg),
  localparam type         rsp_t      = `TL_RSP_T(Cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic inject_i, // see header
  input  req_t req_i,
  output rsp_t rsp_o
);
  import tl_pkg::*;
  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  localparam int unsigned ByteW    = Cfg.DataWidth;
  localparam type         chan_d_t = `TL_CHAN_D_T(Cfg);

  // Memory, one entry per byte.
  logic [7:0] mem[addr_t];
  function automatic logic [7:0] rd_byte(input addr_t a);
    return mem.exists(a) ? mem[a] : 8'h00;
  endfunction

  typedef struct {
    a_opcode_e op;
    size_t     size;
    source_t   src;
    addr_t     base; // request address, aligned to the bus word
  } held_t;

  // State. Only the process below writes it, with blocking assignments.
  held_t       a_cur;     // request whose A beats are being accepted
  int unsigned a_cnt;     // A beats of `a_cur` accepted so far
  held_t       held_q[$]; // fully accepted, not yet answered
  held_t       d_cur;     // request being answered
  bit          d_busy;    // `d_cur` is valid
  int unsigned d_cnt;     // D beats of `d_cur` accepted so far
  bit          d_inj;     // the presented beat has inverted data
  bit          injected;  // `inject_i` has been used
  int unsigned stall;     // cycles left before the next response may start

  // Outputs, registered. Written with non-blocking assignments: other processes sample them at the
  // same clock edge.
  logic    a_ready_q, d_valid_q;
  chan_d_t d_q;
  always_comb begin
    rsp_o         = '0;
    rsp_o.a_ready = a_ready_q;
    rsp_o.d_valid = d_valid_q;
    rsp_o.d       = d_q;
  end

  /// Beat `idx` of the response to `r`.
  function automatic chan_d_t d_beat(input held_t r, input int unsigned idx, input bit inject);
    chan_d_t   d = '0;
    d_opcode_e dop = a_to_d_opcode(r.op);
    logic      deny = (r.op == ArithmeticData) || (r.op == LogicalData);
    d.opcode  = dop;
    d.size    = r.size;
    d.source  = r.src;
    d.denied  = deny;
    d.corrupt = deny && d_opcode_has_data(dop);
    if (d_opcode_has_data(dop) && !deny) begin
      for (int unsigned b = 0; b < ByteW; b++) begin
        logic [7:0] v = rd_byte(r.base + idx * ByteW + b);
        d.data[8*b +: 8] = inject ? ~v : v;
      end
    end
    return d;
  endfunction

  // Plain `always` with blocking assignments for the state: IEEE 1800 §6.21 forbids non-blocking
  // assignment to an associative array, and the queue is easier to update in place.
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      held_q.delete();
      a_cnt    = 0;
      d_busy   = 1'b0;
      d_cnt    = 0;
      d_inj    = 1'b0;
      injected = 1'b0;
      stall    = 0;
      a_ready_q <= 1'b0;
      d_valid_q <= 1'b0;
      d_q       <= '0;
    end else begin
      automatic bit new_beat = 1'b0; // present a new D beat in the next cycle

      // A: accept a beat. The first beat of a message holds a place for it.
      if (req_i.a_valid && a_ready_q) begin
        automatic int unsigned a_nb;
        if (a_cnt == 0) begin
          a_cur.op   = req_i.a.opcode;
          a_cur.size = req_i.a.size;
          a_cur.src  = req_i.a.source;
          a_cur.base = req_i.a.address & ~addr_t'(ByteW - 1);
        end
        if ((a_cur.op == PutFullData) || (a_cur.op == PutPartialData)) begin
          for (int unsigned b = 0; b < ByteW; b++) begin
            if (req_i.a.mask[b]) mem[a_cur.base+a_cnt*ByteW+b] = req_i.a.data[8*b +: 8];
          end
        end
        a_nb = tl_num_beats(a_opcode_has_data(a_cur.op), int'(a_cur.size), ByteW);
        if (a_cnt + 1 == a_nb) begin
          held_q.push_back(a_cur);
          a_cnt = 0;
        end else begin
          a_cnt++;
        end
      end

      // D: a beat was accepted.
      if (d_valid_q && req_i.d_ready) begin
        automatic int unsigned d_nb = tl_num_beats(
            d_opcode_has_data(a_to_d_opcode(d_cur.op)), int'(d_cur.size), ByteW
        );
        if (d_inj) injected = 1'b1;
        if (d_cnt + 1 == d_nb) begin
          d_busy = 1'b0;
          d_cnt  = 0;
          stall  = $urandom_range(0, MaxStall);
        end else begin
          d_cnt++;
          new_beat = 1'b1;
        end
      end

      // D: start the next response.
      if (!d_busy && (stall > 0)) begin
        stall--;
      end else if (!d_busy && (held_q.size() > 0)) begin
        automatic int unsigned idx = OutOfOrder ? $urandom_range(0, held_q.size() - 1) : 0;
        d_cur = held_q[idx];
        held_q.delete(idx);
        d_busy   = 1'b1;
        d_cnt    = 0;
        new_beat = 1'b1;
      end

      // Outputs for the next cycle. A rejected D beat stays as it is.
      if (new_beat) begin
        d_inj = inject_i &&
                !injected &&
                (d_cnt == 0) &&
                (d_cur.op != ArithmeticData) &&
                (d_cur.op != LogicalData) &&
                d_opcode_has_data(a_to_d_opcode(d_cur.op));
        d_q <= d_beat(d_cur, d_cnt, d_inj);
      end
      d_valid_q <= d_busy;
      // Take a new message only if there is room for it; finish a burst once started.
      a_ready_q <= (a_cnt != 0) || (held_q.size() + int'(d_busy) < MaxOutstanding);
    end
  end
endmodule
