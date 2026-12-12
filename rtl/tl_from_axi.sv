// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// AXI4 to TileLink. The subordinate port is AXI, with `Cfg` a `tl_axi_pkg::axi_cfg_t`; the manager
// port's config is `tl_axi_pkg::tl_from_axi_cfg(Cfg, MaxSize, NumTags, Atomics)`.
//
// A burst becomes aligned messages of at most `2**MaxSize` bytes, in the order of its beats, and
// each TileLink beat is one AXI beat. INCR, WRAP and FIXED bursts, narrow ones as a message per
// beat. The first beat of an unaligned burst is aligned down to its size: a read gets the whole
// beat, a write only the bytes its `strb` selects.
//
//   AR                  -> Get; D -> R
//   AW and W            -> PutPartialData, `mask` = `strb`; D -> B
//   AW AtomicLoad/Store -> ArithmeticData or LogicalData; D -> R (not for Store) and B. CLR is AND on
//   AW AtomicSwap          the inverted operand, Swap is LogicalData SWAP
//
// SLVERR without a message: AtomicCompare, a big-endian ADD, MIN or MAX, an atomic of more than one
// beat or 8 bytes or not aligned to its size, and every atomic without `Atomics`. A denied or
// corrupt beat gives SLVERR. Exclusive accesses get OKAY, as from a slave without them; `cache`,
// `prot`, `qos`, `region` and `user` are dropped.
//
// R goes out in the order of the ARs and B in the order of the AWs, for all IDs together, so any
// number of transactions with one ID can be in flight. Read data waits in a buffer of `RdBufBeats`
// beats, taken when its Get goes out, so D is always ready. Up to `NumTags` messages and
// `NumWrTxn` writes are in flight. One transaction at a time is split, ARs and AWs in turn; W is
// taken for the AW at hand, as its messages go out. Messages go out in the order of the AXI
// requests, so the TileLink side must keep the order of messages to one address.
//
// W reaches A, and A's ready AR, AW and W, without a register.

`include "tilelink/typedef.svh"
`include "tilelink/axi_typedef.svh"
`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_from_axi #(
  parameter tl_axi_pkg::axi_cfg_t Cfg        = tl_axi_pkg::AxiDefaultCfg,
  /// Largest message, log2 of its bytes. At least a bus word, at most 4 KiB.
  parameter int unsigned          MaxSize    = 6,
  /// Messages in flight.
  parameter int unsigned          NumTags    = 4,
  /// Beats of read data waiting for R. At least a message of `MaxSize`.
  parameter int unsigned          RdBufBeats = 2 ** (MaxSize - $clog2(Cfg.DataWidth) + 1),
  /// AXI writes in flight, from AW to B.
  parameter int unsigned          NumWrTxn   = 4,
  /// AXI atomics become TileLink atomics. Without, they get SLVERR.
  parameter bit Atomics = 1'b1,
  localparam tl_pkg::tl_cfg_t MstCfg = tl_axi_pkg::tl_from_axi_cfg(Cfg, MaxSize, NumTags, Atomics),
  localparam type slv_req_t = `TL_AXI_REQ_T(Cfg),
  localparam type slv_rsp_t = `TL_AXI_RSP_T(Cfg),
  localparam type mst_req_t = `TL_REQ_T(MstCfg),
  localparam type mst_rsp_t = `TL_RSP_T(MstCfg)
) (
  input  logic     clk_i,
  input  logic     rst_ni,
  /// Subordinate port, facing the AXI master.
  input  slv_req_t slv_req_i,
  output slv_rsp_t slv_rsp_o,
  /// Manager port, facing the TileLink slave.
  output mst_req_t mst_req_o,
  input  mst_rsp_t mst_rsp_i
);
  import tl_pkg::*;
  import tl_axi_pkg::*;

  localparam int unsigned LgBus    = $clog2(Cfg.DataWidth);
  localparam int unsigned PageW    = (Cfg.AddrWidth < 12) ? Cfg.AddrWidth : 12; // a burst stays in 4 KiB
  localparam int unsigned AtomicLg = MstCfg.AtomicSize;
  localparam int unsigned MaxBeats = 2 ** (MaxSize - LgBus); // of a message
  localparam int unsigned BufIdxW  = chl_pkg::idx_width(RdBufBeats);
  localparam int unsigned BufCntW  = chl_pkg::count_width(RdBufBeats);
  localparam int unsigned SlotIdxW = chl_pkg::idx_width(NumWrTxn);
  localparam int unsigned SlotCntW = chl_pkg::count_width(NumWrTxn);
  localparam int unsigned TagIdxW  = chl_pkg::idx_width(NumTags);

  `CHL_STATIC_ASSERT(cfg, tl_axi_pkg::axi_cfg_valid(Cfg), "inconsistent Cfg; build it with axi_cfg")
  `CHL_STATIC_ASSERT(max_size, (MaxSize >= LgBus) && (MaxSize <= 12),
                     "MaxSize must be at least a bus word and at most 4 KiB")
  `CHL_STATIC_ASSERT(num_tags, NumTags >= 1, "NumTags must be at least 1")
  `CHL_STATIC_ASSERT(rd_buf_beats, RdBufBeats >= MaxBeats,
                     "RdBufBeats must hold a message of MaxSize")
  `CHL_STATIC_ASSERT(num_wr_txn, NumWrTxn >= 1, "NumWrTxn must be at least 1")

  `TL_TYPEDEF_FIELDS_ANON_T(MstCfg)
  typedef logic [Cfg.IdWidth-1:0] id_t;
  typedef logic [PageW-1:0] page_t;
  typedef logic [BufIdxW-1:0] buf_idx_t;
  typedef logic [BufCntW-1:0] buf_cnt_t;
  typedef logic [SlotIdxW-1:0] slot_idx_t;
  typedef logic [SlotCntW-1:0] slot_cnt_t;
  typedef logic [TagIdxW-1:0] tag_t;
  typedef logic [tl_beat_cnt_width(MstCfg)-1:0] beat_t; // beats of a message, minus one
  typedef logic [8:0] len_t;                            // AXI beats, 1 to 256

  /// `a + b` on the ring of read buffer entries; `b` is at most `RdBufBeats`.
  function automatic buf_idx_t buf_add(input buf_idx_t a, input buf_cnt_t b);
    logic [BufCntW:0] s = (BufCntW + 1)'(a) + (BufCntW + 1)'(b);
    return buf_idx_t'((s >= (BufCntW + 1)'(RdBufBeats)) ? (s - (BufCntW + 1)'(RdBufBeats)) : s);
  endfunction

  /// Offset of entry `e` from entry `base`, on the ring of read buffer entries.
  function automatic buf_cnt_t buf_off(input int unsigned e, input buf_idx_t base);
    return buf_cnt_t'((e >= int'(base)) ? (e - int'(base)) : (e + RdBufBeats - int'(base)));
  endfunction

  /// Next write slot on the ring.
  function automatic slot_idx_t slot_next(input slot_idx_t i);
    return (i == slot_idx_t'(NumWrTxn - 1)) ? '0 : i + slot_idx_t'(1);
  endfunction

  /// Byte lanes of an aligned access (§4.5).
  function automatic mask_t nat_mask(input size_t size, input addr_t addr);
    mask_t m;
    for (int unsigned l = 0; l < Cfg.DataWidth; l++) begin
      m[l] = (((addr_t'(l) ^ addr) & addr_t'(Cfg.DataWidth - 1)) >> size) == '0;
    end
    return m;
  endfunction

  // ------------------------------------------------------------------------------------------------
  // The transaction at hand
  // ------------------------------------------------------------------------------------------------

  typedef struct packed {
    logic       valid;
    logic       write;
    id_t        id;
    addr_t      addr; // of the next message
    logic [2:0] size; // of an AXI beat, log2 bytes
    page_t      wrap; // address bits that count up: all for INCR, the WRAP container, none for FIXED
    len_t       left;   // AXI beats left
    logic       atop;   // an atomic, sent as one
    logic       reject; // a write answered here with SLVERR
    logic       want_r; // the AW expects R beats
    a_opcode_e  op;     // of an atomic
    logic [2:0] param;
    logic       invert; // the atomic's operand
    slot_idx_t  slot;   // of a write
  } cur_t;

  cur_t cur_d, cur_q;

  // An AW's atomic: whether it is one, its TileLink message, and whether it is answered here.
  typedef struct packed {
    logic       atop;
    logic       want_r;
    logic       reject;
    a_opcode_e  op;
    logic [2:0] param;
    logic       invert;
  } atop_t;

  function automatic atop_t decode_atop(
    input logic [5:0] atop,
    input logic [7:0] len,
    input logic [2:0] size,
    input addr_t      addr
  );
    atop_t        a;
    logic         arith;
    axi_atop_op_e o;
    a        = '0;
    a.atop   = (atop[5:4] != AtopNone);
    a.want_r = atop[5];
    o        = axi_atop_op_e'(atop[2:0]);
    arith    = 1'b0;
    a.op     = LogicalData;
    if (atop[5:4] == AtopSwapCmp) begin
      a.param  = LogicSwap;
      a.reject = (atop[2:0] != 3'b000); // AtomicCompare
    end else begin
      case (o)
        AtopClr: begin
          a.param  = LogicAnd;
          a.invert = 1'b1;
        end
        AtopEor: a.param = LogicXor;
        AtopSet: a.param = LogicOr;
        default: begin
          arith = 1'b1;
          a.op  = ArithmeticData;
          case (o)
            AtopSMax: a.param = ArithMax;
            AtopSMin: a.param = ArithMin;
            AtopUMax: a.param = ArithMaxU;
            AtopUMin: a.param = ArithMinU;
            default: a.param = ArithAdd;
          endcase
        end
      endcase
    end
    if (!Atomics ||
        (arith && atop[3]) ||
        (len != '0) ||
        (int'(size) > AtomicLg) ||
        ((addr & addr_t'((1 << size) - 1)) != '0)) begin
      a.reject = 1'b1;
    end
    if (!a.atop) a.reject = 1'b0;
    return a;
  endfunction

  // ---- Taking an AR or an AW, in turn ----

  logic      cur_end; // the transaction at hand finishes this cycle
  logic      cur_free;
  logic      prio_ar_d, prio_ar_q;
  logic      slot_free;
  logic      aw_req, take_ar, take_aw;
  slot_idx_t wr_tail_q;
  atop_t     aw_atop;

  assign cur_free = !cur_q.valid || cur_end;
  assign aw_req   = slv_req_i.aw_valid && slot_free;
  assign take_ar  = cur_free && slv_req_i.ar_valid && (prio_ar_q || !aw_req);
  assign take_aw  = cur_free && aw_req && (!prio_ar_q || !slv_req_i.ar_valid);
  assign aw_atop  = decode_atop(slv_req_i.aw.atop, slv_req_i.aw.len, slv_req_i.aw.size,
                                slv_req_i.aw.addr);

  always_comb begin
    prio_ar_d = prio_ar_q;
    if (take_ar) prio_ar_d = 1'b0;
    if (take_aw) prio_ar_d = 1'b1;
  end

  `CHL_FF(prio_ar_q, prio_ar_d, 1'b1)

  /// The transaction an AR or AW starts.
  function automatic cur_t start(
    input logic       write,
    input id_t        id,
    input addr_t      addr,
    input logic [7:0] len,
    input logic [2:0] size,
    input axi_burst_e burst,
    input atop_t      a,
    input slot_idx_t  slot
  );
    cur_t c;
    c.valid  = 1'b1;
    c.write  = write;
    c.id     = id;
    c.addr   = addr & ~addr_t'((1 << size) - 1);
    c.size   = size;
    c.left   = len_t'(len) + len_t'(1);
    c.atop   = a.atop && !a.reject;
    c.reject = a.reject;
    c.want_r = a.want_r;
    c.op     = a.op;
    c.param  = a.param;
    c.invert = a.invert;
    c.slot   = slot;
    case (burst)
      BurstFixed: c.wrap = '0;
      BurstWrap: c.wrap = page_t'(((32'(len) + 1) << size) - 1);
      default: c.wrap = '1;
    endcase
    return c;
  endfunction

  // ---- Splitting it into messages ----

  logic [3:0] lg_msg;           // log2 bytes of the message at hand
  len_t       p_beats;          // its beats
  beat_t      pbeat_d, pbeat_q; // its beats sent so far
  logic       p_last;           // the current beat is its last
  logic       p_done;           // its last beat goes out
  addr_t      next_addr;

  // The largest aligned message that fits in the beats left; a beat for narrow, FIXED and atomic
  // transactions.
  always_comb begin
    lg_msg = 4'(cur_q.size);
    if ((int'(cur_q.size) == LgBus) && (cur_q.wrap != '0) && !cur_q.atop && !cur_q.reject) begin
      for (int unsigned l = LgBus + 1; l <= MaxSize; l++) begin
        if (((cur_q.addr & addr_t'((1 << l) - 1)) == '0) &&
            (int'(cur_q.left) >= (1 << (l - LgBus)))) begin
          lg_msg = 4'(l);
        end
      end
    end
  end

  assign p_beats = (int'(lg_msg) > LgBus) ? len_t'(1 << (lg_msg - 4'(LgBus))) : len_t'(1);
  assign p_last  = (len_t'(pbeat_q) + len_t'(1) == p_beats);
  // The message is `2**lg_msg` bytes, and a burst does not cross 4 KiB.
  page_t page, page_next;
  assign page      = page_t'(cur_q.addr);
  assign page_next = (page & ~cur_q.wrap) | ((page + (page_t'(1) << lg_msg)) & cur_q.wrap);
  assign next_addr = (cur_q.addr & ~addr_t'({PageW{1'b1}})) | addr_t'(page_next);

  // ---- Tags ----

  typedef struct packed {
    logic      rd;    // writes the read buffer
    logic      wr;    // counts for a write slot
    buf_idx_t  entry; // the read buffer entry of its first beat
    slot_idx_t slot;
  } tag_info_t;

  logic [NumTags-1:0] tag_busy_d, tag_busy_q, tag_set, tag_clr;
  tag_info_t          tag_info_q[NumTags];
  logic      tag_free;
  tag_t      tag_new;
  tag_t      p_tag_q; // of the message at hand, after its first beat
  tag_t      a_tag;
  tag_info_t new_info;

  chl_find_first #(
    .Width(NumTags),
    .Value(chl_pkg::FindZero)
  ) i_tag_find (
    .in_i   (tag_busy_q),
    .found_o(tag_free),
    .idx_o  (tag_new)
  );

  // ---- Read buffer room ----

  buf_cnt_t buf_cnt_q, buf_cnt_d;
  buf_idx_t buf_tail_q, buf_tail_d, buf_head_q, buf_head_d;
  buf_cnt_t buf_room;
  assign buf_room = buf_cnt_t'(RdBufBeats) - buf_cnt_q;

  // ---- A and W ----

  logic is_read, is_put;
  logic a_valid, a_hs, w_hs, first;
  logic room_ok;
  logic reject_ok; // a rejected write may take a W beat

  assign is_read   = cur_q.valid && !cur_q.write;
  assign is_put    = cur_q.valid && cur_q.write && !cur_q.reject;
  assign first     = (pbeat_q == '0);
  assign room_ok   = is_read ? (buf_room >= buf_cnt_t'(p_beats)) :
                     (!cur_q.want_r || (buf_room != '0));
  assign reject_ok = cur_q.valid && cur_q.reject && room_ok;

  assign a_valid = (is_read && tag_free && room_ok) ||
                   (is_put &&
                    slv_req_i.w_valid &&
                    (!first || tag_free) &&
                    (!cur_q.atop || room_ok));
  assign a_hs    = a_valid && mst_rsp_i.a_ready;
  assign w_hs    = slv_req_i.w_valid && slv_rsp_o.w_ready;

  always_comb begin
    mst_req_o           = '0;
    mst_req_o.a_valid   = a_valid;
    mst_req_o.a.size    = size_t'(lg_msg);
    mst_req_o.a.source  = source_t'(a_tag);
    mst_req_o.a.address = cur_q.addr;
    mst_req_o.a.mask    = nat_mask(size_t'(lg_msg), cur_q.addr);
    if (is_read) begin
      mst_req_o.a.opcode = Get;
    end else if (cur_q.atop) begin
      mst_req_o.a.opcode = cur_q.op;
      mst_req_o.a.param  = cur_q.param;
      mst_req_o.a.data   = cur_q.invert ? ~slv_req_i.w.data : slv_req_i.w.data;
    end else begin
      mst_req_o.a.opcode = PutPartialData;
      mst_req_o.a.mask   = mst_req_o.a.mask & slv_req_i.w.strb;
      mst_req_o.a.data   = slv_req_i.w.data;
    end
    mst_req_o.d_ready = 1'b1;
  end

  // A message's beats keep its tag: only its first beat takes one.
  assign p_done  = (is_read && a_hs) || (is_put && w_hs && p_last) || (cur_q.reject && w_hs);
  assign cur_end = p_done && (cur_q.left == (cur_q.reject ? len_t'(1) : p_beats));

  always_comb begin
    pbeat_d = pbeat_q;
    if (is_put && w_hs) pbeat_d = p_last ? '0 : pbeat_q + beat_t'(1);
  end

  `CHL_FF(pbeat_q, pbeat_d, '0)

  always_comb begin
    cur_d = cur_q;
    if (p_done) begin
      cur_d.addr = next_addr;
      cur_d.left = cur_q.left - (cur_q.reject ? len_t'(1) : p_beats);
    end
    if (cur_end) cur_d.valid = 1'b0;
    if (take_ar) begin
      cur_d = start(1'b0, slv_req_i.ar.id, slv_req_i.ar.addr, slv_req_i.ar.len, slv_req_i.ar.size,
                    slv_req_i.ar.burst, '0, '0);
    end
    if (take_aw) begin
      cur_d = start(1'b1, slv_req_i.aw.id, slv_req_i.aw.addr, slv_req_i.aw.len, slv_req_i.aw.size,
                    slv_req_i.aw.burst, aw_atop, wr_tail_q);
    end
  end

  `CHL_FF(cur_q, cur_d, '0)

  // ---- Tags in flight ----

  logic tag_take; // the message at hand takes a tag
  assign tag_take = a_hs && (is_read || first);
  assign a_tag    = first ? tag_new : p_tag_q;

  `CHL_FFL(p_tag_q, tag_new, tag_take, '0)

  always_comb begin
    new_info       = '0;
    new_info.rd    = is_read || (cur_q.atop && cur_q.want_r);
    new_info.wr    = cur_q.write;
    new_info.entry = buf_tail_q;
    new_info.slot  = cur_q.slot;
  end

  for (genvar t = 0; t < NumTags; t++) begin : gen_tag
    logic load;
    assign load = tag_take && (tag_new == tag_t'(t));
    `CHL_FFL(tag_info_q[t], new_info, load, '0)
  end

  // ------------------------------------------------------------------------------------------------
  // D
  // ------------------------------------------------------------------------------------------------

  logic      d_hs, d_last, d_err;
  beat_t     d_cnt_d, d_cnt_q; // beats of the message at hand taken so far
  tag_t      d_tag;
  tag_info_t d_info;
  buf_idx_t  d_entry;

  assign d_hs    = mst_rsp_i.d_valid;
  assign d_tag   = tag_t'(mst_rsp_i.d.source);
  // A response may come in the cycle its request goes out.
  assign d_info  = (tag_take && (tag_new == d_tag)) ? new_info : tag_info_q[d_tag];
  assign d_last  = (len_t'(d_cnt_q) + len_t'(1) ==
                    len_t'(tl_msg_beats(MstCfg, d_opcode_has_data(mst_rsp_i.d.opcode),
                                        int'(mst_rsp_i.d.size))));
  assign d_err   = mst_rsp_i.d.denied || mst_rsp_i.d.corrupt;
  assign d_entry = buf_add(d_info.entry, buf_cnt_t'(d_cnt_q));

  always_comb begin
    d_cnt_d = d_cnt_q;
    if (d_hs) d_cnt_d = d_last ? '0 : d_cnt_q + beat_t'(1);
  end

  `CHL_FF(d_cnt_q, d_cnt_d, '0)

  always_comb begin
    tag_set = '0;
    tag_clr = '0;
    if (tag_take) tag_set[tag_new] = 1'b1;
    if (d_hs && d_last) tag_clr[d_tag] = 1'b1;
  end

  // A tag taken and freed in one cycle stays free.
  assign tag_busy_d = (tag_busy_q | tag_set) & ~tag_clr;
  `CHL_FF(tag_busy_q, tag_busy_d, '0)

  // ------------------------------------------------------------------------------------------------
  // Read buffer: entries taken in order as messages go out, written by D in any order, sent on R in
  // order
  // ------------------------------------------------------------------------------------------------

  typedef `TL_AXI_DATA_T(Cfg) axi_data_t;
  axi_data_t buf_data_q[RdBufBeats];
  id_t       buf_id_q[RdBufBeats];
  logic [RdBufBeats-1:0] buf_done_d, buf_done_q; // the entry holds its data
  logic [RdBufBeats-1:0] buf_err_d, buf_err_q;
  logic [RdBufBeats-1:0] buf_last_q;
  logic [RdBufBeats-1:0] buf_take;               // the entry is taken
  logic [RdBufBeats-1:0] buf_wr;                 // D writes the entry
  buf_cnt_t buf_n;                               // entries taken this cycle
  logic     r_hs;

  always_comb begin
    buf_n = '0;
    if (is_read && a_hs) buf_n = buf_cnt_t'(p_beats);
    if ((cur_q.atop && a_hs) || (cur_q.reject && w_hs)) buf_n = buf_cnt_t'(cur_q.want_r);
  end

  always_comb begin
    for (int unsigned e = 0; e < RdBufBeats; e++) begin
      buf_take[e] = (buf_off(e, buf_tail_q) < buf_n);
      buf_wr[e]   = d_hs && d_info.rd && (d_entry == buf_idx_t'(e));
    end
  end

  assign r_hs = slv_rsp_o.r_valid && slv_req_i.r_ready;

  always_comb begin
    buf_done_d = buf_done_q;
    buf_err_d  = buf_err_q;
    if (r_hs) buf_done_d[buf_head_q] = 1'b0;
    for (int unsigned e = 0; e < RdBufBeats; e++) begin
      if (buf_take[e]) begin
        buf_done_d[e] = cur_q.reject; // a rejected atomic's beats are done at once
        buf_err_d[e]  = cur_q.reject;
      end
      if (buf_wr[e]) begin
        buf_done_d[e] = 1'b1;
        buf_err_d[e]  = d_err;
      end
    end
  end

  `CHL_FF(buf_done_q, buf_done_d, '0)
  `CHL_FF(buf_err_q, buf_err_d, '0)

  for (genvar e = 0; e < RdBufBeats; e++) begin : gen_buf
    logic last_d;
    assign last_d = cur_end && (buf_off(e, buf_tail_q) == buf_n - buf_cnt_t'(1));
    `CHL_FFL(buf_data_q[e], mst_rsp_i.d.data, buf_wr[e], '0)
    `CHL_FFL(buf_id_q[e], cur_q.id, buf_take[e], '0)
    `CHL_FFL(buf_last_q[e], last_d, buf_take[e], 1'b0)
  end

  always_comb begin
    buf_tail_d = buf_add(buf_tail_q, buf_n);
    buf_head_d = r_hs ? buf_add(buf_head_q, buf_cnt_t'(1)) : buf_head_q;
    buf_cnt_d  = buf_cnt_q + buf_n - buf_cnt_t'(r_hs);
  end

  `CHL_FF(buf_tail_q, buf_tail_d, '0)
  `CHL_FF(buf_head_q, buf_head_d, '0)
  `CHL_FF(buf_cnt_q, buf_cnt_d, '0)

  // ------------------------------------------------------------------------------------------------
  // Write slots: taken in order with the AW, B in order once every message is answered
  // ------------------------------------------------------------------------------------------------

  id_t slot_id_q[NumWrTxn];
  logic [NumWrTxn-1:0] slot_err_d, slot_err_q;
  logic [NumWrTxn-1:0] slot_sent_d, slot_sent_q; // every message of the write went out
  logic [NumWrTxn-1:0] slot_pend;                // a message of the write is in flight
  slot_idx_t           wr_tail_d, wr_head_d, wr_head_q;
  slot_cnt_t           wr_cnt_d, wr_cnt_q;
  logic b_valid, b_hs;

  assign slot_free = (wr_cnt_q != slot_cnt_t'(NumWrTxn));

  always_comb begin
    slot_pend = '0;
    for (int unsigned t = 0; t < NumTags; t++) begin
      if (tag_busy_q[t] && tag_info_q[t].wr) slot_pend[tag_info_q[t].slot] = 1'b1;
    end
  end

  assign b_valid = (wr_cnt_q != '0) && slot_sent_q[wr_head_q] && !slot_pend[wr_head_q];
  assign b_hs    = b_valid && slv_req_i.b_ready;

  always_comb begin
    slot_err_d  = slot_err_q;
    slot_sent_d = slot_sent_q;
    if (b_hs) slot_sent_d[wr_head_q] = 1'b0;
    if (take_aw) begin
      slot_err_d[wr_tail_q]  = 1'b0;
      slot_sent_d[wr_tail_q] = 1'b0;
    end
    if (cur_q.write && cur_end) begin
      slot_sent_d[cur_q.slot] = 1'b1;
      if (cur_q.reject) slot_err_d[cur_q.slot] = 1'b1;
    end
    if (d_hs && d_info.wr && d_err) slot_err_d[d_info.slot] = 1'b1;
  end

  `CHL_FF(slot_err_q, slot_err_d, '0)
  `CHL_FF(slot_sent_q, slot_sent_d, '0)

  for (genvar s = 0; s < NumWrTxn; s++) begin : gen_slot
    logic load;
    assign load = take_aw && (wr_tail_q == slot_idx_t'(s));
    `CHL_FFL(slot_id_q[s], slv_req_i.aw.id, load, '0)
  end

  always_comb begin
    wr_tail_d = take_aw ? slot_next(wr_tail_q) : wr_tail_q;
    wr_head_d = b_hs ? slot_next(wr_head_q) : wr_head_q;
    wr_cnt_d  = wr_cnt_q + slot_cnt_t'(take_aw) - slot_cnt_t'(b_hs);
  end

  `CHL_FF(wr_tail_q, wr_tail_d, '0)
  `CHL_FF(wr_head_q, wr_head_d, '0)
  `CHL_FF(wr_cnt_q, wr_cnt_d, '0)

  // ------------------------------------------------------------------------------------------------
  // AXI responses
  // ------------------------------------------------------------------------------------------------

  always_comb begin
    slv_rsp_o          = '0;
    slv_rsp_o.ar_ready = cur_free && (prio_ar_q || !aw_req);
    slv_rsp_o.aw_ready = cur_free && slot_free && (!prio_ar_q || !slv_req_i.ar_valid);
    slv_rsp_o.w_ready  = (is_put &&
                          (!first || tag_free) &&
                          (!cur_q.atop || room_ok) &&
                          mst_rsp_i.a_ready) ||
                         reject_ok;

    slv_rsp_o.r_valid = buf_done_q[buf_head_q];
    slv_rsp_o.r.id    = buf_id_q[buf_head_q];
    slv_rsp_o.r.data  = buf_data_q[buf_head_q];
    slv_rsp_o.r.resp  = buf_err_q[buf_head_q] ? RespSlvErr : RespOkay;
    slv_rsp_o.r.last  = buf_last_q[buf_head_q];

    slv_rsp_o.b_valid = b_valid;
    slv_rsp_o.b.id    = slot_id_q[wr_head_q];
    slv_rsp_o.b.resp  = slot_err_q[wr_head_q] ? RespSlvErr : RespOkay;
  end

endmodule
