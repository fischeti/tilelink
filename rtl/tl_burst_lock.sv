// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Tracks the burst on one TileLink channel and holds a select for it.
//
// A burst is in progress from its first accepted beat until its last. The first beat's select is
// held in `sel_o` for the rest of it, so arbiters and routers can keep the burst on one port.
// Single-beat messages never set `busy_o`. On a link without bursts the module has no registers.

`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_burst_lock #(
  parameter tl_pkg::tl_cfg_t Cfg   = tl_pkg::TlDefaultCfg,
  parameter type             sel_t = logic
) (
  input  logic clk_i,
  input  logic rst_ni,
  /// A beat is accepted on the channel.
  input  logic hs_i,
  /// The message on the channel carries data, e.g. `a_opcode_has_data(opcode)`.
  input  logic has_data_i,
  /// Size of the message on the channel.
  input  logic [Cfg.SizeWidth-1:0] size_i,
  /// Select of the beat on the channel; taken on the first beat.
  input  sel_t sel_i,
  /// A burst is in progress: its first beat was accepted, its last was not.
  output logic busy_o,
  /// Select of the burst in progress. Valid while `busy_o` is high.
  output sel_t sel_o
);
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  if (!tl_pkg::tl_has_bursts(Cfg)) begin : gen_no_bursts
    // Single beats only: no burst, no state. `sel_o` is unused while `busy_o` is low.
    assign busy_o = 1'b0;
    assign sel_o  = sel_i;
  end else begin : gen_bursts
    typedef logic [tl_pkg::tl_beat_cnt_width(Cfg)-1:0] cnt_t;

    cnt_t left_d, left_q; // beats left in the burst
    sel_t sel_d, sel_q;

    assign busy_o = (left_q != '0);
    assign sel_o  = sel_q;

    always_comb begin
      left_d = left_q;
      sel_d  = sel_q;
      if (hs_i) begin
        if (left_q == '0) begin
          left_d = cnt_t'(tl_pkg::tl_msg_beats(Cfg, has_data_i, int'(size_i)) - 1);
          sel_d  = sel_i;
        end else begin
          left_d = left_q - 1;
        end
      end
    end

    `CHL_FF(left_q, left_d, '0)
    `CHL_FF(sel_q, sel_d, '0)
  end

endmodule
