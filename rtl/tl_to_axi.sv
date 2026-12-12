// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink to AXI4. The manager port's config is `tl_axi_pkg::tl_to_axi_cfg(Cfg)`, one ID bit wider
// than the source. Every read goes out on the ID `{1, 0...}`, so the slave answers reads in order and
// never interleaves their R beats; a FIFO of sources, one entry per read, gives each its source back.
// A write or an atomic goes out on `{0, source}`, which has at most one transaction in flight.
//
//   Get                         -> AR, INCR, as many beats as the message; R -> AccessAckData
//   PutFullData, PutPartialData -> AW and W, `strb` = mask; B -> AccessAck
//   ArithmeticData, LogicalData -> AW with an AtomicLoad or AtomicSwap and one W beat; R and B ->
//                                  AccessAckData. LogicalData AND is AtomicLoad CLR on the inverted
//                                  operand. One atomic at a time: the next waits for its response
//   Intent                      -> HintAck from a `tl_hint_term`, no transaction
//
// An error response (SLVERR, DECERR) denies the message. On a read burst the first beat's decides
// `denied`, and every beat with an error is `corrupt`. A `corrupt` write beat is written as is.
//
// Each request is held in a register once taken, so the AXI channels keep valid and payload until
// the slave takes them, and AW and W go out independently. Nothing is added to the latency. `cache`
// is Normal Non-cacheable Non-bufferable (`4'b0010`); `lock`, `prot`, `qos`, `region` and `user`
// are zero.
//
// The R beat of an atomic may come in the middle of a read burst: it is kept until the burst ends.

`include "tilelink/typedef.svh"
`include "tilelink/axi_typedef.svh"
`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_to_axi #(
  parameter  tl_pkg::tl_cfg_t      Cfg    = tl_pkg::TlDefaultCfg,
  localparam tl_axi_pkg::axi_cfg_t MstCfg = tl_axi_pkg::tl_to_axi_cfg(Cfg),
  localparam type slv_req_t = `TL_REQ_T(Cfg),
  localparam type slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type mst_req_t = `TL_AXI_REQ_T(MstCfg),
  localparam type mst_rsp_t = `TL_AXI_RSP_T(MstCfg)
) (
  input  logic     clk_i,
  input  logic     rst_ni,
  /// Subordinate port, facing the TileLink master.
  input  slv_req_t slv_req_i,
  output slv_rsp_t slv_rsp_o,
  /// Manager port, facing the AXI slave.
  output mst_req_t mst_req_o,
  input  mst_rsp_t mst_rsp_i
);
  import tl_pkg::*;
  import tl_axi_pkg::*;

  localparam int unsigned LgBus  = $clog2(Cfg.DataWidth);
  localparam int unsigned NumSrc = 2 ** Cfg.MstWidth;
  /// The ID of every read.
  localparam logic [MstCfg.IdWidth-1:0] ReadId = {1'b1, {Cfg.MstWidth{1'b0}}};

  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")
  `CHL_STATIC_ASSERT(data_width, Cfg.DataWidth <= 128, "AXI4 buses are at most 128 bytes wide")
  `CHL_STATIC_ASSERT(max_size, (Cfg.MaxSize <= 12) && (Cfg.MaxSize - LgBus <= 8),
                     "an AXI4 burst is at most 4 KiB and 256 beats; put a tl_fragmenter in front")
  `CHL_STATIC_ASSERT(atomic_size, !Cfg.Atomics || (Cfg.AtomicSize <= 3 && Cfg.AtomicSize <= LgBus),
                     "AXI4 atomics are one beat of at most 8 bytes; put a tl_atomics in front")

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  typedef `TL_CHAN_A_T(Cfg) chan_a_t;
  typedef `TL_CHAN_D_T(Cfg) chan_d_t;

  /// Beats of a message with data, minus one: its AXI `len`.
  function automatic logic [7:0] axi_len(input size_t size);
    return 8'(tl_msg_beats(Cfg, 1'b1, int'(size)) - 1);
  endfunction

  /// AXI `size` of a message: a beat, or less for a message smaller than the bus.
  function automatic logic [2:0] axi_size(input size_t size);
    return (int'(size) > LgBus) ? 3'(LgBus) : 3'(size);
  endfunction

  /// `AWATOP` of an atomic.
  function automatic logic [5:0] axi_atop(input a_opcode_e op, input logic [2:0] param);
    axi_atop_op_e o;
    if (op == LogicalData) begin
      case (param)
        LogicXor: o = AtopEor;
        LogicOr: o = AtopSet;
        LogicAnd: o = AtopClr;
        default: return {AtopSwapCmp, 1'b0, 3'b000}; // LogicSwap: AtomicSwap
      endcase
    end else begin
      case (param)
        ArithMin: o = AtopSMin;
        ArithMax: o = AtopSMax;
        ArithMinU: o = AtopUMin;
        ArithMaxU: o = AtopUMax;
        default: o = AtopAdd;
      endcase
    end
    return {AtopLoad, 1'b0, o};
  endfunction

  // ------------------------------------------------------------------------------------------------
  // Hints
  // ------------------------------------------------------------------------------------------------

  // Behind the hint terminator: the same widths, no Intents.
  slv_req_t req;
  slv_rsp_t rsp;

  tl_hint_term #(
    .Cfg(Cfg)
  ) i_hint_term (
    .clk_i    (clk_i),
    .rst_ni   (rst_ni),
    .slv_req_i(slv_req_i),
    .slv_rsp_o(slv_rsp_o),
    .mst_req_o(req),
    .mst_rsp_i(rsp)
  );

  // ------------------------------------------------------------------------------------------------
  // A: hold the beat, then AR, or AW and W
  // ------------------------------------------------------------------------------------------------

  logic    hold_d, hold_q; // a beat taken from A waits in `held_q`
  chan_a_t held_q;
  logic    a_valid;        // the current beat
  chan_a_t a;
  logic    a_done;         // the current beat is fully sent
  logic    a_hs;           // a beat is taken from A
  logic    hold_load;      // ... and must wait

  assign a_valid     = hold_q || req.a_valid;
  assign a           = hold_q ? held_q : req.a;
  assign rsp.a_ready = !hold_q || a_done;
  assign a_hs        = req.a_valid && rsp.a_ready;

  // A beat taken in the cycle it is fully sent passes straight through.
  assign hold_load = a_hs && (hold_q || !a_done);
  assign hold_d    = hold_load || (hold_q && !a_done);

  `CHL_FF(hold_q, hold_d, 1'b0)
  `CHL_FFL(held_q, req.a, hold_load, '0)

  // Beats of the message left after the current one; zero at a first beat.
  typedef logic [tl_beat_cnt_width(Cfg)-1:0] cnt_t;
  cnt_t a_left_d, a_left_q;
  logic a_first, a_last;
  cnt_t a_beats_m1;

  assign a_beats_m1 = cnt_t'(tl_msg_beats(Cfg, a_opcode_has_data(a.opcode), int'(a.size)) - 1);
  assign a_first    = (a_left_q == '0);
  assign a_last     = a_first ? (a_beats_m1 == '0) : (a_left_q == cnt_t'(1));

  always_comb begin
    a_left_d = a_left_q;
    if (a_done) a_left_d = a_first ? a_beats_m1 : (a_left_q - 1);
    if (!tl_has_bursts(Cfg)) a_left_d = '0;
  end

  `CHL_FF(a_left_q, a_left_d, '0)

  // Inputs of the D arbiter, and which of them took a beat.
  localparam int unsigned InR = 0, InB = 1, InAtop = 2;
  logic [2:0] d_gnt;
  logic       r_is_atop, b_is_atop; // the R or B beat on offer is the atomic's

  logic is_get, is_atomic;
  assign is_get    = (a.opcode == Get);
  assign is_atomic = a_opcode_is_atomic(a.opcode);

  // An atomic waits until the one before has its response.
  logic atop_busy_d, atop_busy_q;
  logic aw_done_d, aw_done_q; // AW of the current beat is taken, its W is not
  logic w_done_d, w_done_q;   // W of the current beat is taken, its AW is not
  logic a_stall, aw_ok, w_ok;
  logic ar_valid, aw_valid, w_valid;

  assign a_stall  = is_atomic && atop_busy_q && !aw_done_q;
  assign ar_valid = a_valid && is_get;
  assign aw_valid = a_valid && !is_get && a_first && !aw_done_q && !a_stall;
  assign w_valid  = a_valid && !is_get && !w_done_q && !a_stall;
  assign aw_ok    = !a_first || aw_done_q || (aw_valid && mst_rsp_i.aw_ready);
  assign w_ok     = w_done_q || (w_valid && mst_rsp_i.w_ready);
  assign a_done   = a_valid && (is_get ? mst_rsp_i.ar_ready : (aw_ok && w_ok));

  always_comb begin
    aw_done_d = aw_done_q || (aw_valid && mst_rsp_i.aw_ready);
    w_done_d  = w_done_q || (w_valid && mst_rsp_i.w_ready);
    if (a_done) begin
      aw_done_d = 1'b0;
      w_done_d  = 1'b0;
    end
  end

  `CHL_FF(aw_done_q, aw_done_d, 1'b0)
  `CHL_FF(w_done_q, w_done_d, 1'b0)

  always_comb begin
    mst_req_o          = '0;
    mst_req_o.ar_valid = ar_valid;
    mst_req_o.ar.id    = ReadId;
    mst_req_o.ar.addr  = a.address;
    mst_req_o.ar.len   = axi_len(a.size);
    mst_req_o.ar.size  = axi_size(a.size);
    mst_req_o.ar.burst = BurstIncr;
    mst_req_o.ar.cache = 4'b0010;

    mst_req_o.aw_valid = aw_valid;
    mst_req_o.aw.id    = {1'b0, a.source};
    mst_req_o.aw.addr  = a.address;
    mst_req_o.aw.len   = is_atomic ? 8'd0 : axi_len(a.size);
    mst_req_o.aw.size  = axi_size(a.size);
    mst_req_o.aw.burst = BurstIncr;
    mst_req_o.aw.cache = 4'b0010;
    mst_req_o.aw.atop  = is_atomic ? axi_atop(a.opcode, a.param) : '0;

    mst_req_o.w_valid = w_valid;
    mst_req_o.w.data  = ((a.opcode == LogicalData) && (a.param == LogicAnd)) ? ~a.data : a.data;
    mst_req_o.w.strb  = a.mask;
    mst_req_o.w.last  = a_last;

    mst_req_o.r_ready = r_is_atop || d_gnt[InR];
    mst_req_o.b_ready = b_is_atop || d_gnt[InB];
  end

  // Size of each source's request, for its response.
  size_t             size_q[NumSrc];
  logic [NumSrc-1:0] size_load;

  assign size_load = (a_done && a_first) ? (NumSrc'(1) << a.source) : '0;

  for (genvar s = 0; s < NumSrc; s++) begin : gen_size
    `CHL_FFL(size_q[s], a.size, size_load[s], '0)
  end

  // The source of each read in flight, oldest first. Its depth is the number of sources, so it is
  // never full.
  source_t rd_src, b_src;
  logic    rd_push, rd_pop;

  assign rd_push = ar_valid && mst_rsp_i.ar_ready;
  assign rd_pop  = d_gnt[InR] && mst_rsp_i.r.last;
  assign b_src   = source_t'(mst_rsp_i.b.id);

  chl_fifo #(
    .data_t(source_t),
    .Depth (NumSrc)
  ) i_rd_src (
    .clk_i  (clk_i),
    .rst_ni (rst_ni),
    .flush_i(1'b0),
    .valid_i(rd_push),
    .ready_o(),
    .data_i (a.source),
    .valid_o(),
    .ready_i(rd_pop),
    .data_o (rd_src),
    .count_o()
  );

  // ------------------------------------------------------------------------------------------------
  // Atomics: R and B into one response
  // ------------------------------------------------------------------------------------------------

  source_t atop_id_q;
  logic    atop_r_d, atop_r_q, atop_b_d, atop_b_q; // its R, its B arrived
  logic    atop_r_err_q, atop_b_err_q;
  data_t   atop_data_q;
  logic    atop_d_hs;                              // its response is taken
  logic    atop_start;                             // its AW is taken
  logic    atop_r_take, atop_b_take;
  logic    r_err, b_err;                           // the R or B beat on offer has an error

  assign r_is_atop   = atop_busy_q && (mst_rsp_i.r.id == {1'b0, atop_id_q});
  assign b_is_atop   = atop_busy_q && (mst_rsp_i.b.id == {1'b0, atop_id_q});
  assign atop_start  = aw_valid && mst_rsp_i.aw_ready && is_atomic;
  assign atop_r_take = mst_rsp_i.r_valid && r_is_atop;
  assign atop_b_take = mst_rsp_i.b_valid && b_is_atop;
  assign r_err       = mst_rsp_i.r.resp[1];
  assign b_err       = mst_rsp_i.b.resp[1];

  always_comb begin
    atop_busy_d = atop_busy_q;
    atop_r_d    = atop_r_q;
    atop_b_d    = atop_b_q;
    if (atop_start) atop_busy_d = 1'b1;
    if (atop_r_take) atop_r_d = 1'b1;
    if (atop_b_take) atop_b_d = 1'b1;
    if (atop_d_hs) begin
      atop_busy_d = 1'b0;
      atop_r_d    = 1'b0;
      atop_b_d    = 1'b0;
    end
  end

  `CHL_FF(atop_busy_q, atop_busy_d, 1'b0)
  `CHL_FF(atop_r_q, atop_r_d, 1'b0)
  `CHL_FF(atop_b_q, atop_b_d, 1'b0)
  `CHL_FFL(atop_id_q, a.source, atop_start, '0)
  `CHL_FFL(atop_data_q, mst_rsp_i.r.data, atop_r_take, '0)
  `CHL_FFL(atop_r_err_q, r_err, atop_r_take, 1'b0)
  `CHL_FFL(atop_b_err_q, b_err, atop_b_take, 1'b0)

  // ------------------------------------------------------------------------------------------------
  // D: R, B and atomics, round robin, an R burst at a time
  // ------------------------------------------------------------------------------------------------

  logic          d_busy;     // a D burst is in progress
  logic          r_denied_q; // its first beat's error
  logic          r_first;    // a first R beat goes out on D
  logic [2:0]    d_req;
  chan_d_t [2:0] d_in;
  logic          d_valid;
  chan_d_t       d_out;
  logic          d_hs;

  always_comb begin
    d_in             = '0;
    d_in[InR].opcode = AccessAckData;
    d_in[InR].size   = size_q[rd_src];
    d_in[InR].source = rd_src;
    d_in[InR].denied = d_busy ? r_denied_q : r_err;
    d_in[InR].data   = mst_rsp_i.r.data;
    d_in[InR].corrupt = d_in[InR].denied || r_err;

    d_in[InB].opcode = AccessAck;
    d_in[InB].size   = size_q[b_src];
    d_in[InB].source = b_src;
    d_in[InB].denied = b_err;

    d_in[InAtop].opcode  = AccessAckData;
    d_in[InAtop].size    = size_q[atop_id_q];
    d_in[InAtop].source  = atop_id_q;
    d_in[InAtop].denied  = atop_r_err_q || atop_b_err_q;
    d_in[InAtop].data    = atop_data_q;
    d_in[InAtop].corrupt = atop_r_err_q || atop_b_err_q;
  end

  // During a burst only R may win.
  always_comb begin
    d_req[InR]    = mst_rsp_i.r_valid && !r_is_atop;
    d_req[InB]    = mst_rsp_i.b_valid && !b_is_atop && !d_busy;
    d_req[InAtop] = atop_r_q && atop_b_q && !d_busy;
  end

  chl_stream_arbiter #(
    .data_t(chan_d_t),
    .NumIn (3)
  ) i_d_arb (
    .clk_i  (clk_i),
    .rst_ni (rst_ni),
    .valid_i(d_req),
    .ready_o(d_gnt),
    .data_i (d_in),
    .valid_o(d_valid),
    .ready_i(req.d_ready),
    .data_o (d_out),
    .idx_o  ()
  );

  assign d_hs      = d_valid && req.d_ready;
  assign atop_d_hs = d_gnt[InAtop];

  tl_burst_lock #(
    .Cfg  (Cfg),
    .sel_t(logic)
  ) i_d_lock (
    .clk_i     (clk_i),
    .rst_ni    (rst_ni),
    .hs_i      (d_hs),
    .has_data_i(d_opcode_has_data(d_out.opcode)),
    .size_i    (d_out.size),
    .sel_i     (1'b0),
    .busy_o    (d_busy),
    .sel_o     ()
  );

  assign r_first = d_gnt[InR] && !d_busy;
  `CHL_FFL(r_denied_q, r_err, r_first, 1'b0)

  assign rsp.d_valid = d_valid;
  assign rsp.d       = d_out;

endmodule
