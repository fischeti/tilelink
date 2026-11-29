// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

`include "tilelink/typedef.svh"

// Simple master. Always ready for responses. Each field of `req_o` has its own variable, so tasks
// never overwrite each other's fields.
module tl_bfm #(
  parameter  tl_pkg::tl_cfg_t Cfg      = tl_pkg::TlDefaultCfg,
  localparam type             req_t    = `TL_REQ_T(Cfg),
  localparam type             rsp_t    = `TL_RSP_T(Cfg),
  localparam type             chan_a_t = `TL_CHAN_A_T(Cfg)
) (
  input  logic clk_i,
  output req_t req_o,
  input  rsp_t rsp_i
);
  import tl_pkg::*;
  localparam int unsigned ByteW = Cfg.DataWidth;

  chan_a_t drv_a;
  logic    drv_avalid;
  logic    drv_dready;
  assign req_o = '{a: drv_a, a_valid: drv_avalid, d_ready: drv_dready};

  // No request, ready for responses.
  task automatic reset();
    drv_a      <= '0;
    drv_avalid <= 1'b0;
    drv_dready <= 1'b1;
  endtask

  // Send all beats of a request. Data changes per beat.
  task automatic send_msg(input chan_a_t a0);
    automatic int unsigned nb = tl_num_beats(a_opcode_has_data(a0.opcode), int'(a0.size), ByteW);
    automatic chan_a_t     a = a0;
    for (int unsigned i = 0; i < nb; i++) begin
      a.data = a0.data + i;
      drv_a      <= a;
      drv_avalid <= 1'b1;
      @(posedge clk_i);
      while (!rsp_i.a_ready) @(posedge clk_i);
    end
    drv_avalid <= 1'b0;
    drv_a      <= '0;
  endtask

  // Like send_msg, but illegally changes the address after the first beat.
  task automatic send_msg_bad_const(input chan_a_t a0);
    automatic int unsigned nb = tl_num_beats(a_opcode_has_data(a0.opcode), int'(a0.size), ByteW);
    automatic chan_a_t     a;
    for (int unsigned i = 0; i < nb; i++) begin
      a      = a0;
      a.data = a0.data + i;
      if (i >= 1) a.address = a0.address ^ 32'h100;
      drv_a      <= a;
      drv_avalid <= 1'b1;
      @(posedge clk_i);
      while (!rsp_i.a_ready) @(posedge clk_i);
    end
    drv_avalid <= 1'b0;
    drv_a      <= '0;
  endtask

  // Show a beat for one cycle, then drop valid even if not accepted (legal).
  task automatic present_then_abort(input chan_a_t a);
    drv_a      <= a;
    drv_avalid <= 1'b1;
    @(posedge clk_i);
    drv_avalid <= 1'b0;
    drv_a      <= '0;
  endtask

  // Show a1, then change it to a2 while still valid (legal if not accepted).
  task automatic present_change_present(input chan_a_t a1, input chan_a_t a2);
    drv_a      <= a1;
    drv_avalid <= 1'b1;
    @(posedge clk_i);
    drv_a <= a2;
    @(posedge clk_i);
    drv_avalid <= 1'b0;
    drv_a      <= '0;
  endtask
endmodule
