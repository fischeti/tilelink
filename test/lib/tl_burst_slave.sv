// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

`include "tilelink/typedef.svh"

// Simple slave, one request at a time. `stall_i` holds a_ready low.
module tl_burst_slave #(
  parameter  tl_pkg::tl_cfg_t Cfg   = tl_pkg::TlDefaultCfg,
  localparam type             req_t = `TL_REQ_T(Cfg),
  localparam type             rsp_t = `TL_RSP_T(Cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic stall_i,
  input  req_t req_i,
  output rsp_t rsp_o
);
  import tl_pkg::*;
  localparam int unsigned ByteW = Cfg.DataWidth;

  typedef enum logic {
    S_REQ,
    S_RESP
  } st_e;
  st_e       st_q;
  a_opcode_e op_q;
  logic [Cfg.SizeWidth-1:0] size_q;
  logic [Cfg.MstWidth-1:0]  src_q;
  int unsigned a_pending_q; // A beats left to accept
  int unsigned d_left_q;    // D beats left after the current one

  function automatic int unsigned resp_beats(a_opcode_e op, logic [Cfg.SizeWidth-1:0] sz);
    return tl_num_beats(d_opcode_has_data(a_to_d_opcode(op)), int'(sz), ByteW);
  endfunction

  always_comb begin
    rsp_o         = '0;
    rsp_o.a_ready = rst_ni && (st_q == S_REQ) && !stall_i;
    if (st_q == S_RESP) begin
      rsp_o.d_valid  = 1'b1;
      rsp_o.d.opcode = a_to_d_opcode(op_q);
      rsp_o.d.size   = size_q;
      rsp_o.d.source = src_q;
      rsp_o.d.data   = 32'hA5A5_A5A5;
    end
  end

  initial forever @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q        <= S_REQ;
      a_pending_q <= 0;
      d_left_q    <= 0;
      op_q        <= PutFullData;
      size_q      <= '0;
      src_q       <= '0;
    end else begin
      case (st_q)
        S_REQ: if (req_i.a_valid && rsp_o.a_ready) begin
          if (a_pending_q == 0) begin
            // first beat of a message
            automatic int unsigned a_nb = tl_num_beats(
                a_opcode_has_data(req_i.a.opcode), int'(req_i.a.size), ByteW
            );
            op_q   <= req_i.a.opcode;
            size_q <= req_i.a.size;
            src_q  <= req_i.a.source;
            if (a_nb > 1) begin
              a_pending_q <= a_nb - 1;
            end else begin
              st_q     <= S_RESP;
              d_left_q <= resp_beats(req_i.a.opcode, req_i.a.size) - 1;
            end
          end else begin
            a_pending_q <= a_pending_q - 1;
            if (a_pending_q == 1) begin
              st_q     <= S_RESP;
              d_left_q <= resp_beats(op_q, size_q) - 1;
            end
          end
        end
        S_RESP: if (req_i.d_ready) begin
          if (d_left_q == 0) st_q <= S_REQ;
          else d_left_q <= d_left_q - 1;
        end
        default: ;
      endcase
    end
  end
endmodule
