// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Checks one channel through a module that passes beats unchanged and in order and holds at most
// `Capacity`: each beat that leaves is the oldest one in, no beat leaves that did not come in, and
// `out_valid_i` is high only with a beat to send. It numbers the beats on both sides modulo more
// than `Capacity` and keeps the one numbered `pick_i`, a free input the harness holds; since the
// proof covers every value, it covers every beat.
//
// It also checks progress. With `Capacity` 0 the channel is wires. With `Buffer`, it is one buffer:
// it takes a beat exactly while it holds fewer than `Capacity` and offers one exactly while it holds
// any. Otherwise it takes a beat at least while empty and offers one at least while full.

`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module tl_fv_in_order #(
  parameter  type         beat_t   = logic,
  parameter  int unsigned Capacity = 1,
  parameter  bit          Buffer   = 1'b1,
  localparam int unsigned SeqWidth = tl_fv_pkg::seq_width(Capacity)
) (
  input logic clk_i,
  input logic rst_ni,
  input logic [SeqWidth-1:0] pick_i,
  input logic  in_valid_i,
  input logic  in_ready_i,
  input beat_t in_beat_i,
  input logic  out_valid_i,
  input logic  out_ready_i,
  input beat_t out_beat_i
);
  typedef logic [SeqWidth-1:0] seq_t;

  logic  in_hs, out_hs, keep;
  seq_t  n_in_q, n_in_d, n_out_q, n_out_d, in_flight;
  beat_t kept_q, expected;

  assign in_hs     = in_valid_i && in_ready_i;
  assign out_hs    = out_valid_i && out_ready_i;
  assign n_in_d    = n_in_q + seq_t'(in_hs);
  assign n_out_d   = n_out_q + seq_t'(out_hs);
  assign in_flight = n_in_q - n_out_q;
  assign keep      = in_hs && (n_in_q == pick_i);
  // A beat that leaves in the cycle it comes in is not kept yet.
  assign expected  = keep ? in_beat_i : kept_q;

  `CHL_FF(n_in_q, n_in_d, '0)
  `CHL_FF(n_out_q, n_out_d, '0)
  `CHL_FFL(kept_q, in_beat_i, keep, '0)

  // A beat out of nothing wraps `in_flight` past `Capacity`.
  `CHL_ASSERT(in_flight, in_flight <= seq_t'(Capacity),
              "more beats in flight than the module holds, or a beat out that never came in")
  `CHL_ASSERT(valid, !out_valid_i || (in_flight != '0) || in_valid_i,
              "valid out with no beat to send")
  `CHL_ASSERT(beat, !(out_hs && (n_out_q == pick_i)) || (out_beat_i == expected),
              "a beat changed, or left out of order")

  if (Capacity == 0) begin : gen_wires
    `CHL_ASSERT(ready_wires, in_ready_i == out_ready_i, "ready is not passed through")
    `CHL_ASSERT(valid_wires, out_valid_i == in_valid_i, "valid is not passed through")
  end else if (Buffer) begin : gen_buffer
    `CHL_ASSERT(ready_buffer, in_ready_i == (in_flight < seq_t'(Capacity)),
                "ready is not high exactly while there is room")
    `CHL_ASSERT(valid_buffer, out_valid_i == (in_flight != '0),
                "valid is not high exactly while a beat is held")
  end else begin : gen_chain
    `CHL_ASSERT(ready_empty, (in_flight != '0) || in_ready_i, "not ready while empty")
    `CHL_ASSERT(valid_full, (in_flight != seq_t'(Capacity)) || out_valid_i,
                "no beat offered while full")
  end

  `CHL_COVER(full, in_flight == seq_t'(Capacity))
endmodule
