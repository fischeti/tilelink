// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_fragmenter`, for `just formal`: one fragmenter under every master and slave
// that keep to the protocol, which `tl_assert` assumes on both links, while it checks the
// fragmenter's side of each, with `MstCfg` on the manager port.
//
// Messages up to `MaxSize` pass through unchanged. A larger one waits until the manager port is
// idle, and is followed from its first beat until both its A and its response are done, with
// nothing else on the manager port meanwhile. Fragment `k` is its opcode, param and source at
// `MaxSize` and `address + k * 2**MaxSize`, sent once fragment `k - 1` is answered; a Put's beats
// are the master's. A Get's fragments' data goes on as one burst, denied as its first fragment is
// and corrupt where a fragment is denied or corrupt; only the last fragment's ack of a Put or
// Intent goes on, denied if any was. A large atomic never reaches the slave and comes back denied
// and corrupt. The response ends once every fragment is answered.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module fv_tl_fragmenter #(
  parameter  int unsigned     MaxSize   = 1,
  parameter  int unsigned     MstWidth  = 2,
  parameter  int unsigned     DataWidth = 2,
  localparam tl_pkg::tl_cfg_t Cfg       = tl_fv_pkg::fv_cfg(1'b1, MstWidth, DataWidth),
  localparam tl_pkg::tl_cfg_t MstCfg    = tl_pkg::tl_fragmenter_cfg(Cfg, MaxSize),
  localparam type             slv_req_t = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type             mst_req_t = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t = `TL_RSP_T(MstCfg)
) (
  input logic     clk_i,
  input logic     rst_ni,
  input slv_req_t slv_req_i,
  input mst_rsp_t mst_rsp_i
);
  import tl_pkg::*;

  localparam int unsigned FragBytes = 2 ** MaxSize;
  localparam int unsigned MaxFrags  = 2 ** (Cfg.MaxSize - MaxSize);

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  typedef logic [$clog2(MaxFrags+1)-1:0] frag_t;

  slv_rsp_t slv_rsp;
  mst_req_t mst_req;

  tl_fragmenter #(
    .Cfg    (Cfg),
    .MaxSize(MaxSize)
  ) i_dut (
    .clk_i    (clk_i),
    .rst_ni   (rst_ni),
    .slv_req_i(slv_req_i),
    .slv_rsp_o(slv_rsp),
    .mst_req_o(mst_req),
    .mst_rsp_i(mst_rsp_i)
  );

  `CHL_ASSUME_RESET_FIRST()

  tl_assert #(
    .Cfg      (Cfg),
    .AssumeMst(1'b1)
  ) i_chk_slv (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .tl_req_i(slv_req_i),
    .tl_rsp_i(slv_rsp)
  );

  tl_assert #(
    .Cfg      (MstCfg),
    .AssumeSlv(1'b1)
  ) i_chk_mst (
    .clk_i   (clk_i),
    .rst_ni  (rst_ni),
    .tl_req_i(mst_req),
    .tl_rsp_i(mst_rsp_i)
  );

  // ------------------------------------------------------------------------------------------------
  // The large message
  // ------------------------------------------------------------------------------------------------

  logic mst_idle;
  always_comb begin
    mst_idle = 1'b1;
    for (int unsigned i = 0; i < 2 ** MstWidth; i++) mst_idle &= !i_chk_mst.track_q[i].valid;
  end

  logic       slv_a_hs, mst_a_hs, slv_d_hs, mst_d_hs;
  logic       offer, start, big, big_d, big_q, a_fin, d_fin, end_now;
  logic       a_done_d, a_done_q, d_done_d, d_done_q;
  a_opcode_e  op, op_q;
  logic [2:0] param, param_q;
  size_t      size, size_q;
  source_t    src, src_q;
  addr_t      addr, addr_q;
  frag_t      frags, frag_d, frag_n, frag_q, ans_d, ans_n, ans_q;
  logic       put, get, atomic, den_d, den_n, den_q, any_d, any_n, any_q;

  assign slv_a_hs = slv_req_i.a_valid && slv_rsp.a_ready;
  assign mst_a_hs = mst_req.a_valid && mst_rsp_i.a_ready;
  assign slv_d_hs = slv_rsp.d_valid && slv_req_i.d_ready;
  assign mst_d_hs = mst_rsp_i.d_valid && mst_req.d_ready;

  // The master offers the first beat of a large message, or it is taken now.
  assign offer = !big_q &&
                 slv_req_i.a_valid &&
                 (i_chk_slv.a_left_q == '0) &&
                 (int'(slv_req_i.a.size) > MaxSize);
  assign start = offer && slv_a_hs;
  assign big   = big_q || start;

  assign op     = big_q ? op_q : slv_req_i.a.opcode;
  assign param  = big_q ? param_q : slv_req_i.a.param;
  assign size   = big_q ? size_q : slv_req_i.a.size;
  assign src    = big_q ? src_q : slv_req_i.a.source;
  assign addr   = big_q ? addr_q : slv_req_i.a.address;
  assign put    = a_opcode_has_data(op);
  assign get    = (op == Get);
  assign atomic = a_opcode_is_atomic(op);
  assign frags  = frag_t'(1 << (int'(size) - MaxSize));

  // Its A ends with the master's last beat, its response with the last beat to the master.
  assign a_fin    = big &&
                    slv_a_hs &&
                    (start ? (tl_msg_beats(Cfg, put, int'(size)) == 1) : (i_chk_slv.a_left_q == 1));
  assign d_fin    = big && i_chk_slv.d_done && (i_chk_slv.d_done_src == src);
  assign end_now  = (a_done_q || a_fin) && (d_done_q || d_fin);
  assign big_d    = big && !end_now;
  assign a_done_d = big_d && (a_done_q || a_fin);
  assign d_done_d = big_d && (d_done_q || d_fin);

  // Fragments sent and answered; a Put's denials, or whether a Get's first beat came.
  always_comb begin
    frag_d = frag_q;
    ans_d  = ans_q;
    den_d  = den_q;
    any_d  = any_q;
    if (big && i_chk_mst.a_new) frag_d = frag_d + 1;
    if (big && i_chk_mst.d_done) ans_d = ans_d + 1;
    if (big && mst_d_hs) begin
      den_d = get ? (any_d ? den_d : mst_rsp_i.d.denied) : (den_d || mst_rsp_i.d.denied);
      any_d = 1'b1;
    end
  end

  `CHL_FF(big_q, big_d, 1'b0)
  `CHL_FF(a_done_q, a_done_d, 1'b0)
  `CHL_FF(d_done_q, d_done_d, 1'b0)
  `CHL_FFL(op_q, slv_req_i.a.opcode, start, Get)
  `CHL_FFL(param_q, slv_req_i.a.param, start, '0)
  `CHL_FFL(size_q, slv_req_i.a.size, start, '0)
  `CHL_FFL(src_q, slv_req_i.a.source, start, '0)
  `CHL_FFL(addr_q, slv_req_i.a.address, start, '0)
  // Cleared once the message ends, for the next one.
  assign frag_n = big_d ? frag_d : '0;
  assign ans_n  = big_d ? ans_d : '0;
  assign den_n  = big_d && den_d;
  assign any_n  = big_d && any_d;

  `CHL_FF(frag_q, frag_n, '0)
  `CHL_FF(ans_q, ans_n, '0)
  `CHL_FF(den_q, den_n, 1'b0)
  `CHL_FF(any_q, any_n, 1'b0)

  // ------------------------------------------------------------------------------------------------
  // A
  // ------------------------------------------------------------------------------------------------

  frag_t k;
  assign k = frag_q;

  `CHL_ASSERT(
      a_through, (big || offer) ||
                 ((mst_req.a == slv_req_i.a) && (mst_req.a_valid == slv_req_i.a_valid) &&
                  (slv_rsp.a_ready == mst_rsp_i.a_ready)), "a message up to MaxSize is not passed through"
  )
  `CHL_ASSERT(a_wait, !(offer && !atomic) || (mst_req.a_valid == (slv_req_i.a_valid && mst_idle)),
              "a large message does not wait for, or does not go once, the manager port is idle")
  `CHL_ASSERT(a_wait_atomic,
              !(offer && atomic) || (!mst_req.a_valid && (slv_rsp.a_ready == mst_idle)),
              "a large atomic is sent on, or not taken once the manager port is idle")
  `CHL_ASSERT(
      frag, !(big && i_chk_mst.a_new) ||
            (!atomic && (k < frags) && (ans_q == k) &&
             (mst_req.a.opcode == op) && (mst_req.a.param == param) &&
             (mst_req.a.source == src) && (int'(mst_req.a.size) == MaxSize) &&
             (mst_req.a.address == addr + addr_t'(int'(k) * FragBytes))), "a fragment is not the next piece of its message, or the previous one is unanswered"
  )
  `CHL_ASSERT(
      put_beats, !(big && put && !atomic) ||
                 ((mst_a_hs == slv_a_hs) &&
                  (!mst_a_hs || ((mst_req.a.mask == slv_req_i.a.mask) &&
                                 (mst_req.a.data == slv_req_i.a.data) &&
                                 (mst_req.a.corrupt == slv_req_i.a.corrupt)))), "a Put's beats on the manager port are not the master's"
  )
  `CHL_ASSERT(get_beats, !(big_q && !put) || !slv_a_hs, "a Get's or Intent's fragment takes a beat")
  `CHL_ASSERT(
      get_next, !(big_q && !put && !atomic && (frag_q == ans_q) && (frag_q < frags)) ||
                mst_req.a_valid, "a Get's or Intent's next fragment is not sent once the previous one is answered"
  )
  `CHL_ASSERT(
      put_next, !(big_q && put && !atomic &&
                  ((i_chk_mst.a_left_q != '0) || ((frag_q == ans_q) && (frag_q < frags)))) ||
                (mst_req.a_valid == slv_req_i.a_valid), "a Put's beats do not go on once the previous fragment is answered"
  )
  `CHL_ASSERT(atomic_taken, !(big_q && atomic && !a_done_q) || slv_rsp.a_ready,
              "a large atomic's beats are not taken")
  `CHL_ASSERT(atomic_held, !(big && atomic) || !mst_req.a_valid, "a large atomic reaches the slave")

  // ------------------------------------------------------------------------------------------------
  // D
  // ------------------------------------------------------------------------------------------------

  logic last;
  assign last = (ans_q == frags - 1);

  // Once the manager port is idle under a large message, a D beat can only be for its first
  // fragment, offered and not yet taken.
  `CHL_ASSERT(
      d_through, big || (offer && mst_idle) ||
                 ((slv_rsp.d_valid == mst_rsp_i.d_valid) &&
                  (!mst_rsp_i.d_valid || ((slv_rsp.d == mst_rsp_i.d) &&
                                          (mst_req.d_ready == slv_req_i.d_ready)))), "a response to a message up to MaxSize is not passed through"
  )
  `CHL_ASSERT(
      d_get, !(big && get) ||
             ((slv_rsp.d_valid == mst_rsp_i.d_valid) &&
              (!mst_rsp_i.d_valid || (mst_req.d_ready == slv_req_i.d_ready))), "a Get's fragments' data does not go on as it comes"
  )
  `CHL_ASSERT(
      d_get_beat, !(big && get && mst_d_hs) ||
                  ((slv_rsp.d.opcode == AccessAckData) && (slv_rsp.d.size == size) &&
                   (slv_rsp.d.source == src) && (slv_rsp.d.data == mst_rsp_i.d.data) &&
                   (slv_rsp.d.denied == (any_q ? den_q : mst_rsp_i.d.denied)) &&
                   (slv_rsp.d.corrupt == (mst_rsp_i.d.corrupt || mst_rsp_i.d.denied ||
                                          slv_rsp.d.denied))), "a Get's fragments' data does not go on as one response"
  )
  `CHL_ASSERT(
      d_ack, !(big && !get && !atomic && mst_rsp_i.d_valid) ||
             (last ? (slv_rsp.d_valid && (mst_req.d_ready == slv_req_i.d_ready)) :
                     (!slv_rsp.d_valid && mst_req.d_ready)), "a Put's or Intent's acks are not merged into the last one"
  )
  `CHL_ASSERT(
      d_ack_beat, !(big && !get && !atomic && mst_d_hs && last) ||
                  ((slv_rsp.d.opcode == mst_rsp_i.d.opcode) && (slv_rsp.d.size == size) &&
                   (slv_rsp.d.source == src) &&
                   (slv_rsp.d.denied == (den_q || mst_rsp_i.d.denied))), "the merged ack of a Put or Intent is not its message's, or loses a denial"
  )
  `CHL_ASSERT(d_ack_none, !(big && !get && !atomic && !mst_rsp_i.d_valid) || !slv_rsp.d_valid,
              "a Put or Intent is answered without an ack")
  `CHL_ASSERT(
      d_atomic, !(big && atomic && slv_rsp.d_valid) ||
                ((slv_rsp.d.opcode == AccessAckData) && (slv_rsp.d.size == size) &&
                 (slv_rsp.d.source == src) && slv_rsp.d.denied && slv_rsp.d.corrupt), "a large atomic's response is not denied and corrupt"
  )
  `CHL_ASSERT(d_atomic_go, !(big_q && atomic && !d_done_q) || slv_rsp.d_valid,
              "a large atomic is not answered")
  `CHL_ASSERT(d_count, !(d_fin && !atomic) || ((frag_d == frags) && (ans_d == frags)),
              "a large message is answered before every fragment is")

  // ------------------------------------------------------------------------------------------------
  // Covers
  // ------------------------------------------------------------------------------------------------

  `CHL_COVER(get, d_fin && get && (frags == MaxFrags))
  `CHL_COVER(put, d_fin && put && !atomic && (frags == MaxFrags))
  `CHL_COVER(intent, d_fin && (op == Intent) && (frags == MaxFrags))
  `CHL_COVER(get_corrupt, big && get && any_q && slv_d_hs && slv_rsp.d.corrupt && !slv_rsp.d.denied)
  `CHL_COVER(put_denied, d_fin && put && !atomic && den_q && !mst_rsp_i.d.denied)
  `CHL_COVER(atomic, d_fin && atomic)
  `CHL_COVER(waits, offer && slv_req_i.a_valid && !mst_idle)
  // A fragment of one beat is answered at its last beat at the earliest.
  if (MaxSize > $clog2(DataWidth)) begin : gen_early_cover
    `CHL_COVER(put_early, d_fin && put && !atomic && !a_done_q && !a_fin)
  end
endmodule
