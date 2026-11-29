// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink error slave. Accepts every request and answers it with `denied` set, so it has no effect.
// Data responses (`Get`, atomics) carry zero data with `corrupt` set on every beat (spec §4.4).
//
// Handles one request at a time: it takes all A beats, then sends all D beats. There is no
// combinational path between A and D.

`include "tilelink/typedef.svh"
`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_err_slv #(
  parameter  tl_pkg::tl_cfg_t Cfg   = tl_pkg::TlDefaultCfg,
  localparam type             req_t = `TL_REQ_T(Cfg),
  localparam type             rsp_t = `TL_RSP_T(Cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  /// Subordinate port, facing the master.
  input  req_t slv_req_i,
  output rsp_t slv_rsp_o
);
  import tl_pkg::*;
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)

  // Beat counter: wide enough for the largest burst.
  typedef logic [tl_beat_cnt_width(Cfg)-1:0] cnt_t;

  /// Number of beats minus one.
  function automatic cnt_t beats_m1(input logic has_data, input size_t size);
    return cnt_t'(tl_msg_beats(Cfg, has_data, int'(size)) - 1);
  endfunction

  // StIdle: wait for a first A beat. StReq: take the rest of the A burst. StRsp: send the D beats.
  typedef enum logic [1:0] {
    StIdle,
    StReq,
    StRsp
  } state_e;

  state_e    state_d, state_q;
  cnt_t      cnt_d, cnt_q; // beats left after the current one
  a_opcode_e op_d, op_q;
  size_t     size_d, size_q;
  source_t   src_d, src_q;

  d_opcode_e d_op;
  logic      a_hs;
  assign d_op = a_to_d_opcode(op_q);
  assign a_hs = slv_req_i.a_valid && slv_rsp_o.a_ready;

  always_comb begin
    slv_rsp_o           = '0;
    slv_rsp_o.a_ready   = (state_q != StRsp);
    slv_rsp_o.d_valid   = (state_q == StRsp);
    slv_rsp_o.d.opcode  = d_op;
    slv_rsp_o.d.size    = size_q;
    slv_rsp_o.d.source  = src_q;
    slv_rsp_o.d.denied  = 1'b1;
    slv_rsp_o.d.corrupt = d_opcode_has_data(d_op);
  end

  always_comb begin
    state_d = state_q;
    cnt_d   = cnt_q;
    op_d    = op_q;
    size_d  = size_q;
    src_d   = src_q;

    unique case (state_q)
      StIdle: begin
        if (a_hs) begin
          op_d   = slv_req_i.a.opcode;
          size_d = slv_req_i.a.size;
          src_d  = slv_req_i.a.source;
          cnt_d  = beats_m1(a_opcode_has_data(slv_req_i.a.opcode), slv_req_i.a.size);
          if (cnt_d == '0) begin
            state_d = StRsp;
            cnt_d   = beats_m1(d_opcode_has_data(a_to_d_opcode(slv_req_i.a.opcode)),
                               slv_req_i.a.size);
          end else begin
            state_d = StReq;
            cnt_d   = cnt_d - 1;
          end
        end
      end
      StReq: begin
        if (a_hs) begin
          if (cnt_q == '0) begin
            state_d = StRsp;
            cnt_d   = beats_m1(d_opcode_has_data(d_op), size_q);
          end else begin
            cnt_d = cnt_q - 1;
          end
        end
      end
      StRsp: begin
        if (slv_req_i.d_ready) begin
          if (cnt_q == '0) state_d = StIdle;
          else cnt_d = cnt_q - 1;
        end
      end
      default: state_d = StIdle;
    endcase
    if (!tl_has_bursts(Cfg)) cnt_d = '0; // single beats: no state
  end

  `CHL_FF(state_q, state_d, StIdle)
  `CHL_FF(cnt_q, cnt_d, '0)
  `CHL_FF(op_q, op_d, Get)
  `CHL_FF(size_q, size_d, '0)
  `CHL_FF(src_q, src_d, '0)

endmodule
