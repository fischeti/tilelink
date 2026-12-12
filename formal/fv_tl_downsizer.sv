// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_downsizer`, for `just formal`: one downsizer under every master and slave
// that keep to the protocol, which `tl_assert` assumes on both links, while it checks the
// downsizer's side of each, with `MstCfg` on the narrow manager port.
//
// A: each wide beat goes out as its narrow beats in order, one per active narrow slice, from the
// byte offset of its address. They keep the opcode, param, size, source, address and `corrupt`,
// and carry the slice's mask and data. The master's beat is taken with the first.
// D: the narrow beats of each wide beat are gathered, and only the last goes on. It keeps their
// control fields, is corrupt if any of them is, and carries each narrow beat's data in the bytes the
// message's address and size make active, which the harness takes from the request on A.
// The covers show a wide Put and Get burst, a message smaller than the narrow bus at a nonzero
// slice, and a wide beat corrupt by an earlier narrow beat.
//
// With `Conv`, the DUT is a `tl_width_conv` with its own manager config, `tl_width_conv_cfg`.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module fv_tl_downsizer #(
  parameter  bit          Bursts       = 1'b1,
  parameter  int unsigned DataWidth    = 4,
  parameter  int unsigned MstDataWidth = 2,
  parameter  int unsigned MstWidth     = 2,
  parameter  bit          Conv         = 1'b0,
  localparam tl_pkg::tl_cfg_t Cfg       = tl_fv_pkg::fv_cfg(Bursts, MstWidth, DataWidth),
  localparam tl_pkg::tl_cfg_t MstCfg    = Conv ? tl_pkg::tl_width_conv_cfg(Cfg, MstDataWidth) :
                                          tl_pkg::tl_downsizer_cfg(Cfg, MstDataWidth),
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

  localparam int unsigned LgBus  = $clog2(DataWidth);
  localparam int unsigned LgMst  = $clog2(MstDataWidth);
  localparam int unsigned Ratio  = DataWidth / MstDataWidth;
  localparam int unsigned NumSrc = 2 ** MstWidth;

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  localparam type chan_a_t = `TL_CHAN_A_T(Cfg);
  typedef logic [$clog2(Ratio+1)-1:0] cnt_t;
  typedef logic [MstDataWidth-1:0] nmask_t;
  typedef logic [8*MstDataWidth-1:0] ndata_t;

  slv_rsp_t slv_rsp;
  mst_req_t mst_req;

  if (Conv) begin : gen_conv
    tl_width_conv #(
      .Cfg         (Cfg),
      .MstDataWidth(MstDataWidth)
    ) i_dut (
      .clk_i    (clk_i),
      .rst_ni   (rst_ni),
      .slv_req_i(slv_req_i),
      .slv_rsp_o(slv_rsp),
      .mst_req_o(mst_req),
      .mst_rsp_i(mst_rsp_i)
    );
  end else begin : gen_downsizer
    tl_downsizer #(
      .Cfg         (Cfg),
      .MstDataWidth(MstDataWidth)
    ) i_dut (
      .clk_i    (clk_i),
      .rst_ni   (rst_ni),
      .slv_req_i(slv_req_i),
      .slv_rsp_o(slv_rsp),
      .mst_req_o(mst_req),
      .mst_rsp_i(mst_rsp_i)
    );
  end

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

  /// Narrow beats of one wide beat of a message.
  function automatic cnt_t n_beats(input logic has_data, input int unsigned size);
    if (!has_data || (size <= LgMst)) return cnt_t'(1);
    return cnt_t'(1 << (((size < LgBus) ? size : LgBus) - LgMst));
  endfunction

  /// Byte offset in a wide beat of the first narrow slice of a message.
  function automatic int unsigned base(input addr_t address, input int unsigned size);
    if (size >= LgBus) return 0;
    return (int'(address) % DataWidth) & ~(MstDataWidth - 1);
  endfunction

  // ------------------------------------------------------------------------------------------------
  // A
  // ------------------------------------------------------------------------------------------------

  chan_a_t     w_q, a_cur;
  cnt_t        a_k_d, a_k_q, a_n;
  int unsigned a_off;
  nmask_t      a_mask;
  ndata_t      a_data;
  logic        slv_a_hs, mst_a_hs;

  assign slv_a_hs = slv_req_i.a_valid && slv_rsp.a_ready;
  assign mst_a_hs = mst_req.a_valid && mst_rsp_i.a_ready;
  assign a_cur    = (a_k_q == '0) ? slv_req_i.a : w_q;
  assign a_n      = n_beats(a_opcode_has_data(a_cur.opcode), int'(a_cur.size));
  assign a_off    = base(a_cur.address, int'(a_cur.size)) + int'(a_k_q) * MstDataWidth;
  assign a_mask   = nmask_t'(a_cur.mask >> a_off);
  assign a_data   = ndata_t'(a_cur.data >> (8 * a_off));
  assign a_k_d    = !mst_a_hs ? a_k_q : (a_k_q == a_n - 1) ? '0 : a_k_q + 1;

  `CHL_FF(a_k_q, a_k_d, '0)
  `CHL_FFL(w_q, slv_req_i.a, slv_a_hs, '0)

  `CHL_ASSERT(
      a_beat, !mst_req.a_valid ||
              ((mst_req.a.opcode == a_cur.opcode) && (mst_req.a.param == a_cur.param) &&
               (mst_req.a.size == a_cur.size) && (mst_req.a.source == a_cur.source) &&
               (mst_req.a.address == a_cur.address) &&
               (mst_req.a.corrupt == a_cur.corrupt) && (mst_req.a.mask == a_mask) &&
               (mst_req.a.data == a_data)), "a narrow A beat is not the next slice of its wide beat"
  )
  `CHL_ASSERT(
      a_flow, (mst_req.a_valid == ((a_k_q == '0) ? slv_req_i.a_valid : 1'b1)) &&
              (slv_rsp.a_ready == ((a_k_q == '0) && mst_rsp_i.a_ready)), "a wide beat is not taken with its first narrow beat, or the rest do not follow"
  )

  // ------------------------------------------------------------------------------------------------
  // D
  // ------------------------------------------------------------------------------------------------

  // The address of each source's request, from the master's first beat.
  addr_t [NumSrc-1:0] addr_d, addr_q;
  always_comb begin
    addr_d = addr_q;
    if (i_chk_slv.a_new) addr_d[slv_req_i.a.source] = slv_req_i.a.address;
  end
  `CHL_FF(addr_q, addr_d, '0)

  cnt_t        d_j_d, d_j_q, d_n;
  data_t       d_buf_d, d_buf_q, d_lanes;
  logic        d_cor_d, d_cor_q, d_last, d_data, mst_d_hs, slv_d_hs;
  addr_t       d_addr;
  int unsigned d_size;

  assign mst_d_hs = mst_rsp_i.d_valid && mst_req.d_ready;
  assign slv_d_hs = slv_rsp.d_valid && slv_req_i.d_ready;
  assign d_data   = d_opcode_has_data(mst_rsp_i.d.opcode);
  assign d_size   = int'(mst_rsp_i.d.size);
  assign d_n      = n_beats(d_data, d_size);
  assign d_last   = (d_j_q == d_n - 1);
  // `addr_d`: a response may come in the cycle of its request.
  assign d_addr   = addr_d[mst_rsp_i.d.source];

  // The gathered beat with the current narrow beat in its slice, and the bytes the message uses.
  always_comb begin
    d_buf_d = d_buf_q;
    for (int unsigned i = 0; i < Ratio; i++) begin
      if (i * MstDataWidth == base(d_addr, d_size) + int'(d_j_q) * MstDataWidth) begin
        d_buf_d[8*MstDataWidth*i +: 8*MstDataWidth] = mst_rsp_i.d.data;
      end
    end
    d_lanes = '1;
    if (d_size < LgBus) begin
      d_lanes = '0;
      for (int unsigned b = 0; b < DataWidth; b++) begin
        if ((b >= int'(d_addr) % DataWidth) && (b < int'(d_addr) % DataWidth + (1 << d_size))) begin
          d_lanes[8*b +: 8] = 8'hff;
        end
      end
    end
  end
  assign d_cor_d = !mst_d_hs ? d_cor_q : !d_last && (d_cor_q || mst_rsp_i.d.corrupt);
  assign d_j_d   = !mst_d_hs ? d_j_q : d_last ? '0 : d_j_q + 1;

  `CHL_FF(d_j_q, d_j_d, '0)
  `CHL_FF(d_cor_q, d_cor_d, 1'b0)
  `CHL_FFL(d_buf_q, d_buf_d, mst_d_hs, '0)

  `CHL_ASSERT(
      d_flow, (slv_rsp.d_valid == (mst_rsp_i.d_valid && d_last)) &&
              (mst_req.d_ready == (!d_last || slv_req_i.d_ready)), "a wide D beat does not go on exactly with the last of its narrow beats"
  )
  `CHL_ASSERT(
      d_beat, !slv_rsp.d_valid ||
              ((slv_rsp.d.opcode == mst_rsp_i.d.opcode) &&
               (slv_rsp.d.param == mst_rsp_i.d.param) &&
               (slv_rsp.d.size == mst_rsp_i.d.size) &&
               (slv_rsp.d.source == mst_rsp_i.d.source) &&
               (slv_rsp.d.sink == mst_rsp_i.d.sink) &&
               (slv_rsp.d.denied == mst_rsp_i.d.denied) &&
               (slv_rsp.d.corrupt == (d_cor_q || mst_rsp_i.d.corrupt))), "a wide D beat does not keep its narrow beats' fields, or loses a corrupt"
  )
  `CHL_ASSERT(d_bytes, !(slv_d_hs && d_data) || (((slv_rsp.d.data ^ d_buf_d) & d_lanes) == '0),
              "a wide D beat does not carry its narrow beats' data in the message's bytes")

  // ------------------------------------------------------------------------------------------------
  // Covers
  // ------------------------------------------------------------------------------------------------

  if (Ratio > 1) begin : gen_covers
    `CHL_COVER(put_burst, i_chk_slv.a_new && a_opcode_has_data(slv_req_i.a.opcode) &&
                          (int'(slv_req_i.a.size) == Cfg.MaxSize))
    `CHL_COVER(get_burst, slv_d_hs && d_data && (d_size == LgBus + 1) && (i_chk_slv.d_left_q == 1))
    if (LgMst > 0) begin : gen_small
      `CHL_COVER(small, slv_d_hs && d_data && (d_size < LgMst) && (base(d_addr, d_size) != 0))
    end
    `CHL_COVER(corrupt, slv_d_hs && d_cor_q && !mst_rsp_i.d.corrupt)
  end
endmodule
