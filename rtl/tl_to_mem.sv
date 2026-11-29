// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink to an SRAM-style memory interface.
//
//   Get                         -> one read per D beat, AccessAckData with the read data
//   PutFullData, PutPartialData -> one write per A beat (`mem_be_o` = mask), AccessAck after the
//                                  last write's `mem_rvalid_i`
//   Intent                      -> HintAck, no access
//   ArithmeticData, LogicalData -> a read and a write, by a `tl_atomics` in front; larger than a
//                                  bus word: denied. On a link without atomics it is wires.
//
// Memory interface: `mem_req_o` and the request fields stay stable until `mem_gnt_i`. Every granted
// request, read or write, gets one `mem_rvalid_i`, in order, any number of cycles later.
// `MaxOutstanding` bounds the granted requests whose response the D channel has not yet taken; the
// responses are buffered, so `mem_rvalid_i` is never stalled.
//
// Responses come back in request order, except an atomic's: it may come before or after those of
// other requests in flight. A `corrupt` write beat is written as is.

`include "tilelink/typedef.svh"
`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_to_mem #(
  parameter  tl_pkg::tl_cfg_t Cfg            = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     MaxOutstanding = 2,
  localparam type             req_t          = `TL_REQ_T(Cfg),
  localparam type             rsp_t          = `TL_RSP_T(Cfg),
  localparam type             addr_t         = `TL_ADDR_T(Cfg),
  localparam type             data_t         = `TL_DATA_T(Cfg),
  localparam type             mask_t         = `TL_MASK_T(Cfg)
) (
  input  logic  clk_i,
  input  logic  rst_ni,
  /// Subordinate port, facing the master.
  input  req_t  slv_req_i,
  output rsp_t  slv_rsp_o,
  /// Memory port. `mem_addr_o` is a byte address, aligned to the data width.
  output logic  mem_req_o,
  input  logic  mem_gnt_i,
  output addr_t mem_addr_o,
  output logic  mem_we_o,
  output data_t mem_wdata_o,
  output mask_t mem_be_o,
  input  logic  mem_rvalid_i,
  input  data_t mem_rdata_i
);
  import tl_pkg::*;
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")

  // Atomics become a Get and a Put, so none reaches the logic below.
  req_t req;
  rsp_t rsp;

  tl_atomics #(
    .Cfg(Cfg)
  ) i_atomics (
    .clk_i    (clk_i),
    .rst_ni   (rst_ni),
    .slv_req_i(slv_req_i),
    .slv_rsp_o(slv_rsp_o),
    .mst_req_o(req),
    .mst_rsp_i(rsp)
  );

  typedef `TL_SIZE_T(Cfg) size_t;
  typedef `TL_SOURCE_T(Cfg) source_t;
  localparam type chan_a_t = `TL_CHAN_A_T(Cfg);
  typedef logic [tl_beat_cnt_width(Cfg)-1:0] cnt_t;
  typedef logic [$clog2(MaxOutstanding+1)-1:0] credit_t;

  typedef struct packed {
    a_opcode_e op;
    size_t     size;
    source_t   source;
  } desc_t;

  function automatic logic is_put(input a_opcode_e op);
    return (op == PutFullData) || (op == PutPartialData);
  endfunction

  // Memory accesses of a message: reads per D beat for Get, writes per A beat for Put.
  function automatic cnt_t accesses_m1(input a_opcode_e op, input size_t size);
    if (op == Get) return cnt_t'(tl_msg_beats(Cfg, 1'b1, int'(size)) - 1);
    return cnt_t'(tl_msg_beats(Cfg, a_opcode_has_data(op), int'(size)) - 1);
  endfunction

  // ------------------------------------------------------------------------------------------------
  // A: buffer, then one memory access per step
  // ------------------------------------------------------------------------------------------------

  // A buffered beat stays put until it is used, so the memory request is stable until granted.
  chan_a_t a;
  logic    a_valid, a_pop;

  chl_fifo #(
    .data_t(chan_a_t),
    .Depth (2)
  ) i_a_fifo (
    .clk_i  (clk_i),
    .rst_ni (rst_ni),
    .flush_i(1'b0),
    .valid_i(req.a_valid),
    .ready_o(rsp.a_ready),
    .data_i (req.a),
    .valid_o(a_valid),
    .ready_i(a_pop),
    .data_o (a),
    .count_o()
  );

  // Descriptors of the messages whose D response is not done yet.
  desc_t desc_in, desc;
  logic  desc_ready, desc_valid, desc_push, desc_pop;

  chl_fifo #(
    .data_t(desc_t),
    .Depth (MaxOutstanding)
  ) i_desc_fifo (
    .clk_i  (clk_i),
    .rst_ni (rst_ni),
    .flush_i(1'b0),
    .valid_i(desc_push),
    .ready_o(desc_ready),
    .data_i (desc_in),
    .valid_o(desc_valid),
    .ready_i(desc_pop),
    .data_o (desc),
    .count_o()
  );

  cnt_t    a_cnt_d, a_cnt_q;   // accesses (Get) or beats (others) of the message done so far
  credit_t credit_d, credit_q; // granted accesses whose response is not yet taken
  logic    a_go, a_step, a_mem, rsp_pop;

  // The first step of a message needs room for its descriptor.
  assign a_go      = a_valid && ((a_cnt_q != '0) || desc_ready);
  assign a_mem     = (a.opcode == Get) || is_put(a.opcode);
  assign mem_req_o = a_go && a_mem && (credit_q < credit_t'(MaxOutstanding));
  assign a_step    = a_mem ? (mem_req_o && mem_gnt_i) : a_go;

  assign mem_addr_o  = (a.address & ~addr_t'(Cfg.DataWidth - 1)) + addr_t'(a_cnt_q) * Cfg.DataWidth;
  assign mem_we_o    = is_put(a.opcode);
  assign mem_wdata_o = a.data;
  assign mem_be_o    = a.mask;

  assign desc_in   = '{op: a.opcode, size: a.size, source: a.source};
  assign desc_push = a_step && (a_cnt_q == '0);

  always_comb begin
    a_cnt_d = a_cnt_q;
    a_pop   = 1'b0;
    if (a_step) begin
      if (a_cnt_q == accesses_m1(a.opcode, a.size)) a_cnt_d = '0;
      else a_cnt_d = a_cnt_q + 1;
      // A Get beat stays until its last read; any other beat is used up by one step.
      a_pop = (a.opcode != Get) || (a_cnt_q == accesses_m1(a.opcode, a.size));
    end
    if (!tl_has_bursts(Cfg)) a_cnt_d = '0; // single beats: no state
  end

  always_comb begin
    credit_d = credit_q;
    if (mem_req_o && mem_gnt_i) credit_d = credit_d + 1;
    if (rsp_pop) credit_d = credit_d - 1;
  end

  `CHL_FF(a_cnt_q, a_cnt_d, '0)
  `CHL_FF(credit_q, credit_d, '0)

  // ------------------------------------------------------------------------------------------------
  // D: one response per descriptor
  // ------------------------------------------------------------------------------------------------

  // Memory responses, in request order. The credits keep the FIFO from overflowing. A response
  // that is used as it arrives, with the FIFO empty, bypasses it, so a Get gets one beat per cycle
  // with only two credits.
  data_t rsp_data, rsp_fifo_data;
  logic  rsp_valid, rsp_fifo_valid;

  chl_fifo #(
    .data_t(data_t),
    .Depth (MaxOutstanding)
  ) i_rsp_fifo (
    .clk_i  (clk_i),
    .rst_ni (rst_ni),
    .flush_i(1'b0),
    .valid_i(mem_rvalid_i && (rsp_fifo_valid || !rsp_pop)),
    .ready_o(),
    .data_i (mem_rdata_i),
    .valid_o(rsp_fifo_valid),
    .ready_i(rsp_fifo_valid && rsp_pop),
    .data_o (rsp_fifo_data),
    .count_o()
  );

  assign rsp_valid = rsp_fifo_valid || mem_rvalid_i;
  assign rsp_data  = rsp_fifo_valid ? rsp_fifo_data : mem_rdata_i;

  cnt_t      d_cnt_d, d_cnt_q; // D beats (Get) or write responses (Put) done so far
  cnt_t      d_last;           // index of the last of them
  d_opcode_e d_op;
  logic      d_hs;

  assign d_op   = a_to_d_opcode(desc.op);
  assign d_last = is_put(desc.op) ? accesses_m1(desc.op, desc.size) :
                  cnt_t'(tl_msg_beats(Cfg, d_opcode_has_data(d_op), int'(desc.size)) - 1);
  assign d_hs   = rsp.d_valid && req.d_ready;

  always_comb begin
    rsp.d        = '0;
    rsp.d.opcode = d_op;
    rsp.d.size   = desc.size;
    rsp.d.source = desc.source;
    rsp.d.data   = (desc.op == Get) ? rsp_data : '0;
    rsp.d_valid  = 1'b0;
    rsp_pop      = 1'b0;
    if (desc_valid) begin
      if (desc.op == Get) begin
        rsp.d_valid = rsp_valid;
        rsp_pop     = d_hs;
      end else if (is_put(desc.op)) begin
        // Earlier write responses are taken silently; the last one sends the AccessAck.
        rsp.d_valid = rsp_valid && (d_cnt_q == d_last);
        rsp_pop     = rsp_valid && ((d_cnt_q != d_last) || d_hs);
      end else begin
        rsp.d_valid = 1'b1;
      end
    end
  end

  always_comb begin
    d_cnt_d  = d_cnt_q;
    desc_pop = 1'b0;
    if (d_hs || (is_put(desc.op) && rsp_pop)) begin
      if (d_cnt_q == d_last) begin
        d_cnt_d  = '0;
        desc_pop = 1'b1;
      end else begin
        d_cnt_d = d_cnt_q + 1;
      end
    end
    if (!tl_has_bursts(Cfg)) d_cnt_d = '0; // single beats: no state
  end

  `CHL_FF(d_cnt_q, d_cnt_d, '0)

endmodule
