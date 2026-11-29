// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

`include "tilelink/typedef.svh"

// Checks the order in which `tl_atomics` sends messages to the slave, a memory that applies a write
// when it takes it. `n_bad` counts:
//   * an atomic's Get sent while a Put or another atomic is in flight,
//   * a Put that overlaps an atomic, sent between the atomic's Get and the answer to its Put,
//   * an atomic's Put without its Get.
// Coverage: `n_past_get` atomics' Gets sent while a Get or Intent was in flight, `n_during` messages
// sent between an atomic's Get and the answer to its Put, `n_stalled` cycles in which a Put that
// overlaps the atomic waits on the master side meanwhile.
module tl_atomics_order_chk #(
  parameter  tl_pkg::tl_cfg_t Cfg      = tl_pkg::TlDefaultCfg,
  localparam type             up_req_t = `TL_REQ_T(Cfg),
  localparam type             up_rsp_t = `TL_RSP_T(Cfg),
  localparam type             dn_req_t = `TL_REQ_T(Cfg),
  localparam type             dn_rsp_t = `TL_RSP_T(Cfg)
) (
  input logic    clk_i,
  input logic    rst_ni,
  /// The adapter's master side.
  input up_req_t up_req_i,
  input up_rsp_t up_rsp_i,
  /// The adapter's slave side.
  input dn_req_t dn_req_i,
  input dn_rsp_t dn_rsp_i
);
  import tl_pkg::*;

  int unsigned n_bad, n_past_get, n_during, n_stalled;

  bit          up_atomic[2**Cfg.MstWidth]; // this source's request is an atomic
  int unsigned gets, puts;                 // in flight on the slave side; an Intent counts as a Get
  int unsigned a_left, d_left;             // beats left of the slave side's A and D messages
  bit          rmw;                        // between an atomic's Get and the answer to its Put
  logic [Cfg.MstWidth-1:0] rmw_src;
  longint unsigned         rmw_lo, rmw_hi; // the atomic's bytes

  function automatic bit hits(input longint unsigned addr, input int unsigned size);
    return (addr < rmw_hi) && (addr + (64'd1 << size) > rmw_lo);
  endfunction

  // A before D: a Put answered in the cycle another message is sent still counts as in flight.
  initial forever @(posedge clk_i) begin
    if (rst_ni) begin
      if (up_req_i.a_valid && up_rsp_i.a_ready) begin
        up_atomic[up_req_i.a.source] = a_opcode_is_atomic(up_req_i.a.opcode);
      end
      if (rmw &&
          up_req_i.a_valid &&
          !up_rsp_i.a_ready &&
          a_opcode_has_data(up_req_i.a.opcode) &&
          !a_opcode_is_atomic(up_req_i.a.opcode) &&
          hits(64'(up_req_i.a.address), int'(up_req_i.a.size))) n_stalled++;

      if (dn_req_i.a_valid && dn_rsp_i.a_ready) begin
        if (a_left == 0) begin
          automatic bit put = a_opcode_has_data(dn_req_i.a.opcode);
          if (up_atomic[dn_req_i.a.source]) begin
            if (!put) begin
              if (rmw || (puts != 0)) n_bad++;
              if (gets != 0) n_past_get++;
              rmw     = 1'b1;
              rmw_src = dn_req_i.a.source;
              rmw_lo  = 64'(dn_req_i.a.address);
              rmw_hi  = rmw_lo + (64'd1 << dn_req_i.a.size);
            end else if (!rmw || (dn_req_i.a.source != rmw_src)) begin
              n_bad++;
            end
          end else if (rmw) begin
            n_during++;
            if (put && hits(64'(dn_req_i.a.address), int'(dn_req_i.a.size))) n_bad++;
          end
          if (put) puts++;
          else gets++;
          a_left = tl_num_beats(put, int'(dn_req_i.a.size), Cfg.DataWidth);
        end
        a_left--;
      end

      if (dn_rsp_i.d_valid && dn_req_i.d_ready) begin
        if (d_left == 0) d_left = tl_num_beats(d_opcode_has_data(dn_rsp_i.d.opcode),
                                               int'(dn_rsp_i.d.size), Cfg.DataWidth);
        d_left--;
        if (d_left == 0) begin
          if (dn_rsp_i.d.opcode == AccessAck) puts--;
          else gets--;
          // The Put is answered, or a denied or corrupt Get skips it.
          if (rmw &&
              (dn_rsp_i.d.source == rmw_src) &&
              ((dn_rsp_i.d.opcode == AccessAck) || dn_rsp_i.d.denied || dn_rsp_i.d.corrupt)) begin
            rmw = 1'b0;
          end
        end
      end
    end
  end
endmodule
