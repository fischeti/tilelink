// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Checks one channel through a clock-domain crossing that passes beats unchanged and in order and
// holds at most `Capacity`: each beat that leaves is the oldest one in, no beat leaves that did not
// come in, `out_valid_i` is high only with a beat to send, and no more than `Capacity` are held.
// Beats come in on `in_clk_i` and leave on `out_clk_i`. It numbers them on both sides modulo more
// than `Capacity` and keeps the one numbered `pick_i`, a free input that holds on both clocks; since
// the proof covers every value, it covers every beat.

`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module tl_fv_cdc_order #(
  parameter  type         beat_t   = logic,
  parameter  int unsigned Capacity = 2,
  localparam int unsigned SeqWidth = tl_fv_pkg::seq_width(Capacity)
) (
  input logic rst_ni,
  input logic [SeqWidth-1:0] pick_i,
  input logic  in_clk_i,
  input logic  in_valid_i,
  input logic  in_ready_i,
  input beat_t in_beat_i,
  input logic  out_clk_i,
  input logic  out_valid_i,
  input logic  out_ready_i,
  input beat_t out_beat_i
);
  typedef logic [SeqWidth-1:0] seq_t;

  logic  in_hs, out_hs, keep;
  seq_t  n_in_q, n_in_d, n_out_q, n_out_d, in_flight, pick_in_q, pick_out_q;
  beat_t kept_q;

  assign in_hs     = in_valid_i && in_ready_i;
  assign out_hs    = out_valid_i && out_ready_i;
  assign in_flight = n_in_q - n_out_q;
  assign keep      = in_hs && (n_in_q == pick_i);

  assign n_in_d  = n_in_q + seq_t'(in_hs);
  assign n_out_d = n_out_q + seq_t'(out_hs);

  `CHL_FF(n_in_q, n_in_d, '0, in_clk_i)
  `CHL_FF(n_out_q, n_out_d, '0, out_clk_i)
  `CHL_FFLNR(kept_q, in_beat_i, keep, in_clk_i)

  // The pick is the same at every edge of either clock.
  `CHL_FF(pick_in_q, pick_i, '0, in_clk_i)
  `CHL_FF(pick_out_q, pick_i, '0, out_clk_i)
  `CHL_ASSUME(pick_held_in, (pick_i == pick_in_q) && (pick_i == pick_out_q), "pick_i changed",
              in_clk_i)
  `CHL_ASSUME(pick_held_out, (pick_i == pick_in_q) && (pick_i == pick_out_q), "pick_i changed",
              out_clk_i)

  // A beat out of nothing wraps `in_flight` past `Capacity`.
  `CHL_ASSERT(in_flight_in, in_flight <= seq_t'(Capacity),
              "more beats in flight than the crossing holds", in_clk_i)
  `CHL_ASSERT(in_flight_out, in_flight <= seq_t'(Capacity),
              "more beats in flight than the crossing holds, or a beat out that never came in",
              out_clk_i)
  `CHL_ASSERT(valid, !out_valid_i || (in_flight != '0), "valid out with no beat to send", out_clk_i)
  `CHL_ASSERT(beat, !(out_hs && (n_out_q == pick_i)) || (out_beat_i == kept_q),
              "a beat changed, or left out of order", out_clk_i)

  `CHL_COVER(full, in_flight == seq_t'(Capacity), in_clk_i)
endmodule
