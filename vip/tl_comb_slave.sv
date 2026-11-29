// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Slave that answers each request in the cycle its first A beat is accepted (spec §4.2), with
// `a_ready` tied to `d_ready` for that beat. A Put burst gets its AccessAck on the first beat, before
// the rest of its A beats. A Get burst sends its other D beats next, with `a_ready` low. Byte lane
// `l` reads `l`, so a test can tell the lanes apart.
// Supports Get, PutFullData, PutPartialData and Intent.

`include "tilelink/typedef.svh"
`include "chlotzli/registers.svh"

module tl_comb_slave #(
  parameter  tl_pkg::tl_cfg_t Cfg   = tl_pkg::TlDefaultCfg,
  localparam type             req_t = `TL_REQ_T(Cfg),
  localparam type             rsp_t = `TL_RSP_T(Cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  req_t req_i,
  output rsp_t rsp_o
);
  import tl_pkg::*;
  localparam type chan_d_t = `TL_CHAN_D_T(Cfg);
  typedef logic [tl_beat_cnt_width(Cfg)-1:0] cnt_t;

  cnt_t        a_left_d, a_left_q; // A beats left of a Put burst
  cnt_t        d_left_d, d_left_q; // D beats left of a Get burst
  chan_d_t     d_held_d, d_held_q; // the Get burst's D beat
  chan_d_t     d_new;
  int unsigned a_beats, d_beats;

  always_comb begin
    d_new        = '0;
    d_new.opcode = a_to_d_opcode(req_i.a.opcode);
    d_new.size   = req_i.a.size;
    d_new.source = req_i.a.source;
    if (d_opcode_has_data(d_new.opcode)) begin
      for (int unsigned l = 0; l < Cfg.DataWidth; l++) d_new.data[8*l +: 8] = 8'(l);
    end
  end

  assign a_beats = tl_num_beats(a_opcode_has_data(req_i.a.opcode), int'(req_i.a.size),
                                Cfg.DataWidth);
  assign d_beats = tl_num_beats(d_opcode_has_data(d_new.opcode), int'(req_i.a.size), Cfg.DataWidth);

  always_comb begin
    rsp_o    = '0;
    a_left_d = a_left_q;
    d_left_d = d_left_q;
    d_held_d = d_held_q;
    if (d_left_q != '0) begin
      rsp_o.d       = d_held_q;
      rsp_o.d_valid = 1'b1;
      if (req_i.d_ready) d_left_d = d_left_q - 1;
    end else if (a_left_q != '0) begin
      rsp_o.a_ready = 1'b1;
      if (req_i.a_valid) a_left_d = a_left_q - 1;
    end else begin
      rsp_o.d       = d_new;
      rsp_o.d_valid = req_i.a_valid;
      rsp_o.a_ready = req_i.d_ready;
      if (req_i.a_valid && req_i.d_ready) begin
        a_left_d = cnt_t'(a_beats - 1);
        d_left_d = cnt_t'(d_beats - 1);
        d_held_d = d_new;
      end
    end
  end

  `CHL_FF(a_left_q, a_left_d, '0)
  `CHL_FF(d_left_q, d_left_d, '0)
  `CHL_FF(d_held_q, d_held_d, '0)

endmodule
