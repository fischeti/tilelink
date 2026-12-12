// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_to_mem`, for `just formal`: one adapter under every master that keeps to
// the protocol, which `tl_assert` assumes, and every memory that answers each granted request
// once, in order, in a later cycle. `tl_assert` checks the adapter's side of the TileLink port and
// both sides of the link behind its `tl_atomics`, where every message is a Get, Put or Intent.
//
// Behind the atomics, the harness follows one read, one write and one Put picked by free held
// indices. Read `r` is beat `r - k` of the Get whose beats `k` and on it is, at that beat's word,
// and its response's data comes back in Get D beat `r`. Write `w` is Put beat `w`, with its data
// and mask at its beat's word. Put `m` is acked only after all writes up to its last are answered.
// A memory request holds until granted, and no more than `MaxOutstanding` wait for a response.
// The covers show a Get and a Put burst, an Intent, an atomic, and every credit in use.
//
// `Part` picks what to prove: 0 the protocol and the memory interface, 1 the reads, 2 the writes.
// Parts 1 and 2 assume what part 0 proves.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module fv_tl_to_mem #(
  parameter  bit          Bursts         = 1'b1,
  parameter  int unsigned MaxOutstanding = 2,
  parameter  int unsigned MstWidth       = 2,
  parameter  int unsigned DataWidth      = 2,
  parameter  int unsigned Part           = 0,
  localparam tl_pkg::tl_cfg_t Cfg   = tl_fv_pkg::fv_cfg(Bursts, MstWidth, DataWidth),
  localparam int unsigned     IdxW  = 4,
  localparam type             req_t = `TL_REQ_T(Cfg),
  localparam type             rsp_t = `TL_RSP_T(Cfg),
  localparam type             idx_t = logic [IdxW-1:0]
) (
  input logic clk_i,
  input logic rst_ni,
  input req_t slv_req_i,
  input logic mem_gnt_i,
  input logic mem_rvalid_i,
  input logic [8*Cfg.DataWidth-1:0] mem_rdata_i,
  /// The read, write and Put to follow, held.
  input idx_t pick_r_i,
  input idx_t pick_w_i,
  input idx_t pick_m_i
);
  import tl_pkg::*;

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  typedef logic [$clog2(MaxOutstanding+2)-1:0] pend_t;

  rsp_t  slv_rsp;
  logic  mem_req, mem_we;
  addr_t mem_addr;
  data_t mem_wdata;
  mask_t mem_be;

  tl_to_mem #(
    .Cfg           (Cfg),
    .MaxOutstanding(MaxOutstanding)
  ) i_dut (
    .clk_i       (clk_i),
    .rst_ni      (rst_ni),
    .slv_req_i   (slv_req_i),
    .slv_rsp_o   (slv_rsp),
    .mem_req_o   (mem_req),
    .mem_gnt_i   (mem_gnt_i),
    .mem_addr_o  (mem_addr),
    .mem_we_o    (mem_we),
    .mem_wdata_o (mem_wdata),
    .mem_be_o    (mem_be),
    .mem_rvalid_i(mem_rvalid_i),
    .mem_rdata_i (mem_rdata_i)
  );

  `CHL_ASSUME_RESET_FIRST()

  tl_assert #(
    .Cfg      (Cfg),
    .AssumeMst(1'b1),
    .AssumeSlv(Part != 0)
  ) i_chk_slv (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .tl_req_i(slv_req_i),
    .tl_rsp_i(slv_rsp)
  );

  // The link behind the atomics, checked on both sides.
  tl_assert #(
    .Cfg      (tl_atomics_cfg(Cfg)),
    .AssumeMst(Part != 0),
    .AssumeSlv(Part != 0)
  ) i_chk_int (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .tl_req_i(i_dut.req),
    .tl_rsp_i(i_dut.rsp)
  );

  req_t int_req;
  rsp_t int_rsp;
  assign int_req = i_dut.req;
  assign int_rsp = i_dut.rsp;

  // The picked indices stay the same.
  idx_t pick_r_q, pick_w_q, pick_m_q;
  always_ff @(posedge clk_i) begin
    pick_r_q <= pick_r_i;
    pick_w_q <= pick_w_i;
    pick_m_q <= pick_m_i;
  end
  `CHL_ASSUME(pick_held, (pick_r_i == pick_r_q) && (pick_w_i == pick_w_q) && (pick_m_i == pick_m_q),
              "the picked indices changed")

  // ------------------------------------------------------------------------------------------------
  // Memory
  // ------------------------------------------------------------------------------------------------

  // Granted requests without a response, oldest first: whether each is a write.
  logic  mem_hs;
  pend_t pend_d, pend_q;
  logic [MaxOutstanding:0] we_d, we_q;
  logic rsp_we;
  assign mem_hs = mem_req && mem_gnt_i;
  assign rsp_we = we_q[0];

  always_comb begin
    we_d   = we_q;
    pend_d = pend_q;
    if (mem_rvalid_i) begin
      we_d   = we_d >> 1;
      pend_d = pend_d - 1;
    end
    if (mem_hs) begin
      we_d[pend_d] = mem_we;
      pend_d       = pend_d + 1;
    end
  end
  `CHL_FF(pend_q, pend_d, '0)
  `CHL_FF(we_q, we_d, '0)

  `CHL_ASSUME(rvalid, !mem_rvalid_i || (pend_q != '0), "a memory response without a request")

  logic  mem_req_q, mem_gnt_q, mem_we_q;
  addr_t mem_addr_q;
  data_t mem_wdata_q;
  mask_t mem_be_q;
  `CHL_FF(mem_req_q, mem_req, 1'b0)
  `CHL_FF(mem_gnt_q, mem_gnt_i, 1'b0)
  `CHL_FF(mem_we_q, mem_we, 1'b0)
  `CHL_FF(mem_addr_q, mem_addr, '0)
  `CHL_FF(mem_wdata_q, mem_wdata, '0)
  `CHL_FF(mem_be_q, mem_be, '0)

  if (Part == 0) begin : gen_mem
    `CHL_ASSERT(
        mem_stable, !(mem_req_q && !mem_gnt_q) ||
                    (mem_req && (mem_we == mem_we_q) && (mem_addr == mem_addr_q) &&
                     (!mem_we || ((mem_wdata == mem_wdata_q) && (mem_be == mem_be_q)))), "a memory request changes before it is granted"
    )
    `CHL_ASSERT(mem_credit, pend_q <= MaxOutstanding,
                "more than MaxOutstanding memory requests wait for a response")
    `CHL_ASSERT(mem_aligned, !mem_req || ((mem_addr & addr_t'(DataWidth - 1)) == '0),
                "a memory address is not aligned to the bus")
  end else begin : gen_mem_given
    `CHL_ASSUME(mem_credit, pend_q <= MaxOutstanding, "more than MaxOutstanding requests wait")
  end

  // ------------------------------------------------------------------------------------------------
  // Reads: Get beats, memory reads and Get D beats, counted in order
  // ------------------------------------------------------------------------------------------------

  idx_t  get_beats_d, get_beats_q, reads_d, reads_q, rsps_d, rsps_q, get_d_d, get_d_q;
  idx_t  rd_pos_q; // the picked read's place among all memory requests
  logic  rd_exp_q, rd_sent_q, rd_got_q;
  addr_t rd_addr_q;
  data_t rd_data_q;
  idx_t  int_a_beats, rd_pos;
  addr_t rd_addr;
  logic  rd_exp_d, rd_sent_d, rd_got_d;
  logic  get_new, rd_in_get, rd_hs, rd_rsp, get_d_hs;
  addr_t base_addr;

  assign int_a_beats = idx_t'(tl_msg_beats(Cfg, 1'b1, int'(int_req.a.size)));
  assign base_addr   = int_req.a.address & ~addr_t'(DataWidth - 1);
  assign get_new     = i_chk_int.a_new && (int_req.a.opcode == Get);
  assign rd_in_get   = get_new && (idx_t'(pick_r_q - get_beats_q) < int_a_beats);
  assign rd_hs       = mem_hs && !mem_we && (reads_q == pick_r_q);
  assign rd_rsp      = mem_rvalid_i && rd_sent_q && !rd_got_q && (rsps_q == rd_pos_q);
  assign get_d_hs    = int_rsp.d_valid && int_req.d_ready && (int_rsp.d.opcode == AccessAckData);

  assign get_beats_d = get_beats_q + (get_new ? int_a_beats : '0);
  assign reads_d     = reads_q + idx_t'(mem_hs && !mem_we);
  assign rsps_d      = rsps_q + idx_t'(mem_rvalid_i);
  assign get_d_d     = get_d_q + idx_t'(get_d_hs);

  `CHL_FF(get_beats_q, get_beats_d, '0)
  `CHL_FF(reads_q, reads_d, '0)
  `CHL_FF(rsps_q, rsps_d, '0)
  `CHL_FF(get_d_q, get_d_d, '0)
  // Each time the picked read comes round, its flags start again.
  assign rd_addr   = base_addr + addr_t'(int'(idx_t'(pick_r_q - get_beats_q)) * DataWidth);
  assign rd_pos    = rsps_q + idx_t'(pend_q);
  assign rd_exp_d  = rd_in_get || rd_exp_q;
  assign rd_sent_d = !rd_in_get && (rd_hs || rd_sent_q);
  assign rd_got_d  = !rd_in_get && (rd_rsp || rd_got_q);

  `CHL_FF(rd_exp_q, rd_exp_d, 1'b0)
  `CHL_FF(rd_sent_q, rd_sent_d, 1'b0)
  `CHL_FF(rd_got_q, rd_got_d, 1'b0)
  `CHL_FFL(rd_addr_q, rd_addr, rd_in_get, '0)
  `CHL_FFL(rd_pos_q, rd_pos, rd_hs, '0)
  `CHL_FFL(rd_data_q, mem_rdata_i, rd_rsp, '0)

  if (Part == 1) begin : gen_reads
    `CHL_ASSERT(read_addr, !rd_hs || (rd_exp_q && (mem_addr == rd_addr_q)),
                "a memory read is not at the word of its Get beat")
    `CHL_ASSERT(
        read_data, !(get_d_hs && (get_d_q == pick_r_q)) ||
                   ((rd_got_q && (int_rsp.d.data == rd_data_q)) ||
                    (rd_rsp && (int_rsp.d.data == mem_rdata_i))), "a Get D beat does not carry the data of its memory read"
    )
  end

  // ------------------------------------------------------------------------------------------------
  // Writes: Put beats and memory writes, counted in order; Put acks after their writes' responses
  // ------------------------------------------------------------------------------------------------

  idx_t  put_beats_d, put_beats_q, writes_d, writes_q, wr_rsps_d, wr_rsps_q;
  idx_t  puts_d, puts_q, acks_d, acks_q, m_writes, m_writes_q, wr_idx;
  addr_t wr_addr;
  logic  wr_exp_d, m_new, m_exp_d;
  idx_t  m_behind; // negative while the picked Put's writes are not all answered
  logic  wr_exp_q, m_exp_q, put_hs, put_new, wr_beat, ack_hs;
  addr_t wr_addr_q;
  data_t wr_data_q;
  mask_t wr_mask_q;

  assign put_hs  = int_req.a_valid &&
                   int_rsp.a_ready &&
                   ((int_req.a.opcode == PutFullData) || (int_req.a.opcode == PutPartialData));
  assign put_new = put_hs && i_chk_int.a_new;
  assign wr_beat = put_hs && (put_beats_q == pick_w_q);
  // The beat's place in its Put.
  assign wr_idx  = i_chk_int.a_new ? '0 : idx_t'(int_a_beats - idx_t'(i_chk_int.a_left_q));
  assign ack_hs  = int_rsp.d_valid && int_req.d_ready && (int_rsp.d.opcode == AccessAck);

  assign put_beats_d = put_beats_q + idx_t'(put_hs);
  assign writes_d    = writes_q + idx_t'(mem_hs && mem_we);
  assign wr_rsps_d   = wr_rsps_q + idx_t'(mem_rvalid_i && rsp_we);
  assign puts_d      = puts_q + idx_t'(put_new);
  assign acks_d      = acks_q + idx_t'(ack_hs);

  `CHL_FF(put_beats_q, put_beats_d, '0)
  `CHL_FF(writes_q, writes_d, '0)
  `CHL_FF(wr_rsps_q, wr_rsps_d, '0)
  `CHL_FF(puts_q, puts_d, '0)
  `CHL_FF(acks_q, acks_d, '0)
  assign wr_addr  = base_addr + addr_t'(int'(wr_idx) * DataWidth);
  assign wr_exp_d = wr_beat || wr_exp_q;
  `CHL_FF(wr_exp_q, wr_exp_d, 1'b0)
  `CHL_FFL(wr_addr_q, wr_addr, wr_beat, '0)
  `CHL_FFL(wr_data_q, int_req.a.data, wr_beat, '0)
  `CHL_FFL(wr_mask_q, int_req.a.mask, wr_beat, '0)
  // The Put to follow: the writes up to its last beat.
  assign m_new    = put_new && (puts_q == pick_m_q);
  assign m_writes = put_beats_q + int_a_beats;
  assign m_exp_d  = m_new || m_exp_q;
  assign m_behind = wr_rsps_d - m_writes_q;
  `CHL_FF(m_exp_q, m_exp_d, 1'b0)
  `CHL_FFL(m_writes_q, m_writes, m_new, '0)

  if (Part == 2) begin : gen_writes
    `CHL_ASSERT(
        write, !(mem_hs && mem_we && (writes_q == pick_w_q)) ||
               (wr_exp_q && (mem_addr == wr_addr_q) && (mem_wdata == wr_data_q) &&
                (mem_be == wr_mask_q)), "a memory write is not the word, data and mask of its Put beat"
    )
    // Counters wrap; the picked Put's writes are answered once their count is not behind.
    `CHL_ASSERT(
        put_ack, !(ack_hs && (acks_q == pick_m_q)) ||
                 (m_exp_q && !m_behind[IdxW-1]), "a Put is acked before all its writes are answered"
    )
  end

  // ------------------------------------------------------------------------------------------------
  // Covers
  // ------------------------------------------------------------------------------------------------

  `CHL_COVER(credits, pend_q == MaxOutstanding)
  `CHL_COVER(intent, i_chk_slv.d_done && (slv_rsp.d.opcode == HintAck))
  if (Bursts) begin : gen_burst_covers
    `CHL_COVER(get_burst, get_d_hs && (int'(int_rsp.d.size) == Cfg.MaxSize) &&
                          (i_chk_int.d_left_q == 1))
    `CHL_COVER(put_burst, ack_hs && (int'(int_rsp.d.size) == Cfg.MaxSize))
    `CHL_COVER(atomic, i_chk_slv.d_done && (i_chk_slv.track_q[i_chk_slv.d_done_src].opcode ==
                                            ArithmeticData))
  end
endmodule
