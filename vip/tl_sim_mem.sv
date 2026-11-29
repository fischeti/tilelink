// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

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

  // Memory, one entry per byte. Only the process below reads and writes it.
  logic [7:0] mem[addr_t];
  function automatic logic [7:0] rd_byte(input addr_t a);
    return mem.exists(a) ? mem[a] : 8'h00;
  endfunction
  function automatic void wr_byte(input addr_t a, input logic [7:0] v);
    mem[a] = v;
  endfunction

  typedef struct {
    a_opcode_e op;
    size_t     size;
    source_t   src;
    addr_t     base; // request address, aligned to the bus word
  } held_t;

  // State. Only the process below writes it.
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

  // State updates are non-blocking, from the automatic copies below. The queue and the memory
  // change in place.
  initial forever @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      held_q.delete();
      a_cnt     <= 0;
      d_busy    <= 1'b0;
      d_cnt     <= 0;
      d_inj     <= 1'b0;
      injected  <= 1'b0;
      stall     <= 0;
      a_ready_q <= 1'b0;
      d_valid_q <= 1'b0;
      d_q       <= '0;
    end else begin
      automatic held_t       a_c = a_cur;
      automatic int unsigned a_n = a_cnt;
      automatic held_t       d_c = d_cur;
      automatic bit          busy = d_busy;
      automatic int unsigned d_n = d_cnt;
      automatic bit          inj = d_inj;
      automatic bit          used = injected;
      automatic int unsigned st = stall;
      automatic bit          new_beat = 1'b0; // present a new D beat in the next cycle

      // A: accept a beat. The first beat of a message holds a place for it.
      if (req_i.a_valid && a_ready_q) begin
        automatic int unsigned a_nb;
        if (a_n == 0) begin
          a_c.op   = req_i.a.opcode;
          a_c.size = req_i.a.size;
          a_c.src  = req_i.a.source;
          a_c.base = req_i.a.address & ~addr_t'(ByteW - 1);
        end
        if ((a_c.op == PutFullData) || (a_c.op == PutPartialData)) begin
          for (int unsigned b = 0; b < ByteW; b++) begin
            if (req_i.a.mask[b]) wr_byte(a_c.base + a_n * ByteW + b, req_i.a.data[8*b +: 8]);
          end
        end
        a_nb = tl_num_beats(a_opcode_has_data(a_c.op), int'(a_c.size), ByteW);
        if (a_n + 1 == a_nb) begin
          held_q.push_back(a_c);
          a_n = 0;
        end else begin
          a_n++;
        end
      end

      // D: a beat was accepted.
      if (d_valid_q && req_i.d_ready) begin
        automatic int unsigned d_nb = tl_num_beats(
            d_opcode_has_data(a_to_d_opcode(d_c.op)), int'(d_c.size), ByteW
        );
        if (inj) used = 1'b1;
        if (d_n + 1 == d_nb) begin
          busy = 1'b0;
          d_n  = 0;
          st   = $urandom_range(0, MaxStall);
        end else begin
          d_n++;
          new_beat = 1'b1;
        end
      end

      // D: start the next response.
      if (!busy && (st > 0)) begin
        st--;
      end else if (!busy && (held_q.size() > 0)) begin
        automatic int unsigned idx = OutOfOrder ? $urandom_range(0, held_q.size() - 1) : 0;
        d_c = held_q[idx];
        held_q.delete(idx);
        busy     = 1'b1;
        d_n      = 0;
        new_beat = 1'b1;
      end

      // Outputs for the next cycle. A rejected D beat stays as it is.
      if (new_beat) begin
        inj = inject_i &&
              !used &&
              (d_n == 0) &&
              (d_c.op != ArithmeticData) &&
              (d_c.op != LogicalData) &&
              d_opcode_has_data(a_to_d_opcode(d_c.op));
        d_q <= d_beat(d_c, d_n, inj);
      end
      d_valid_q <= busy;
      // Take a new message only if there is room for it; finish a burst once started.
      a_ready_q <= (a_n != 0) || (held_q.size() + int'(busy) < MaxOutstanding);

      a_cur    <= a_c;
      a_cnt    <= a_n;
      d_cur    <= d_c;
      d_busy   <= busy;
      d_cnt    <= d_n;
      d_inj    <= inj;
      injected <= used;
      stall    <= st;
    end
  end
endmodule
