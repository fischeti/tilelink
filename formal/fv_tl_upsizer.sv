// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_upsizer`, for `just formal`: one upsizer under every master and slave that
// keep to the protocol, which `tl_assert` assumes on both links, while it checks the upsizer's side
// of each, with `MstCfg` on the wide manager port.
//
// A: the narrow beats of each wide beat are taken, and the wide beat goes out with the last. It
// keeps their control fields, is corrupt if any of them is, and carries each narrow beat's data and
// mask in its slice from the address's byte offset, with no mask bit outside them. A message
// without data has the natural mask of its address and size on the wide bus.
// D: each wide beat goes out as its narrow beats in order, one per active slice from the byte offset
// of the request's address, which the harness takes from A. They keep the wide beat's fields and
// carry the slice's data; the slave's beat is taken with the first.
// The covers show a narrow Put and Get burst, a message smaller than the narrow bus at a nonzero
// slice, and a wide beat corrupt by an earlier narrow beat.
//
// With `Conv`, the DUT is a `tl_width_conv` with its own manager config, `tl_width_conv_cfg`.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module fv_tl_upsizer #(
  parameter  bit          Bursts       = 1'b1,
  parameter  int unsigned DataWidth    = 2,
  parameter  int unsigned MstDataWidth = 4,
  parameter  int unsigned MstWidth     = 2,
  parameter  bit          Conv         = 1'b0,
  localparam tl_pkg::tl_cfg_t Cfg       = tl_fv_pkg::fv_cfg(Bursts, MstWidth, DataWidth),
  localparam tl_pkg::tl_cfg_t MstCfg    = Conv ? tl_pkg::tl_width_conv_cfg(Cfg, MstDataWidth) :
                                          tl_pkg::tl_upsizer_cfg(Cfg, MstDataWidth),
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
  localparam int unsigned Ratio  = MstDataWidth / DataWidth;
  localparam int unsigned NumSrc = 2 ** MstWidth;

  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  localparam type chan_d_t = `TL_CHAN_D_T(MstCfg);
  typedef logic [$clog2(Ratio+1)-1:0] cnt_t;
  typedef logic [MstDataWidth-1:0] wmask_t;
  typedef logic [8*MstDataWidth-1:0] wdata_t;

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
  end else begin : gen_upsizer
    tl_upsizer #(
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
    if (!has_data || (size <= LgBus)) return cnt_t'(1);
    return cnt_t'(1 << (((size < LgMst) ? size : LgMst) - LgBus));
  endfunction

  /// Slice of a wide beat that holds the first narrow beat of a message.
  function automatic int unsigned base(input addr_t address, input int unsigned size);
    if (size >= LgMst) return 0;
    return (int'(address) % MstDataWidth) / DataWidth;
  endfunction

  /// Bytes of a wide beat that `n` narrow beats from slice `b` fill.
  function automatic wmask_t slices(input int unsigned b, input int unsigned n);
    wmask_t m = '0;
    for (int unsigned i = 0; i < MstDataWidth; i++) m[i] = (i / DataWidth >= b) &&
                                                           (i / DataWidth < b + n);
    return m;
  endfunction

  /// Lanes of the wide bus an aligned access uses (§4.5).
  function automatic wmask_t nat_mask(input addr_t address, input int unsigned size);
    int unsigned bytes = 1 << ((size < LgMst) ? size : LgMst);
    int unsigned lo = (int'(address) % MstDataWidth) & ~(bytes - 1);
    wmask_t      m = '0;
    for (int unsigned i = 0; i < MstDataWidth; i++) m[i] = (i >= lo) && (i < lo + bytes);
    return m;
  endfunction

  /// A byte mask as a bit mask.
  function automatic wdata_t bits(input wmask_t m);
    wdata_t d;
    for (int unsigned i = 0; i < MstDataWidth; i++) d[8*i +: 8] = {8{m[i]}};
    return d;
  endfunction

  // ------------------------------------------------------------------------------------------------
  // A
  // ------------------------------------------------------------------------------------------------

  cnt_t        a_j_d, a_j_q, a_n;
  wdata_t      a_buf_d, a_buf_q;
  wmask_t      a_mbuf_d, a_mbuf_q;
  logic        a_cor_d, a_cor_q, a_last, a_data, slv_a_hs, mst_a_hs;
  int unsigned a_size, a_base;

  assign slv_a_hs = slv_req_i.a_valid && slv_rsp.a_ready;
  assign mst_a_hs = mst_req.a_valid && mst_rsp_i.a_ready;
  assign a_data   = a_opcode_has_data(slv_req_i.a.opcode);
  assign a_size   = int'(slv_req_i.a.size);
  assign a_n      = n_beats(a_data, a_size);
  assign a_last   = (a_j_q == a_n - 1);
  assign a_base   = base(slv_req_i.a.address, a_size);

  // The wide beat gathered with the current narrow beat in its slice.
  always_comb begin
    a_buf_d  = (a_j_q == '0) ? '0 : a_buf_q;
    a_mbuf_d = (a_j_q == '0) ? '0 : a_mbuf_q;
    for (int unsigned i = 0; i < Ratio; i++) begin
      if (i == a_base + int'(a_j_q)) begin
        a_buf_d[8*DataWidth*i +: 8*DataWidth] = slv_req_i.a.data;
        a_mbuf_d[DataWidth*i +: DataWidth]    = slv_req_i.a.mask;
      end
    end
  end
  assign a_cor_d = !slv_a_hs ? a_cor_q : !a_last && (a_cor_q || slv_req_i.a.corrupt);
  assign a_j_d   = !slv_a_hs ? a_j_q : a_last ? '0 : a_j_q + 1;

  `CHL_FF(a_j_q, a_j_d, '0)
  `CHL_FF(a_cor_q, a_cor_d, 1'b0)
  `CHL_FFL(a_buf_q, a_buf_d, slv_a_hs, '0)
  `CHL_FFL(a_mbuf_q, a_mbuf_d, slv_a_hs, '0)

  `CHL_ASSERT(
      a_flow, (mst_req.a_valid == (slv_req_i.a_valid && a_last)) &&
              (slv_rsp.a_ready == (!a_last || mst_rsp_i.a_ready)), "a wide A beat does not go out exactly with the last of its narrow beats"
  )
  `CHL_ASSERT(
      a_beat, !mst_req.a_valid ||
              ((mst_req.a.opcode == slv_req_i.a.opcode) &&
               (mst_req.a.param == slv_req_i.a.param) &&
               (mst_req.a.size == slv_req_i.a.size) &&
               (mst_req.a.source == slv_req_i.a.source) &&
               (mst_req.a.address == slv_req_i.a.address) &&
               (mst_req.a.corrupt == (a_cor_q || slv_req_i.a.corrupt))), "a wide A beat does not keep its narrow beats' fields, or loses a corrupt"
  )
  `CHL_ASSERT(
      a_bytes, !(mst_req.a_valid && a_data) ||
               ((mst_req.a.mask == a_mbuf_d) &&
                (((mst_req.a.data ^ a_buf_d) & bits(slices(a_base, int'(a_n)))) == '0)), "a wide A beat does not carry its narrow beats' data and mask in their slices"
  )
  `CHL_ASSERT(
      a_nat_mask, !(mst_req.a_valid && !a_data) ||
                  (mst_req.a.mask == nat_mask(slv_req_i.a.address, a_size)), "a wide A beat without data does not have its natural mask"
  )

  // ------------------------------------------------------------------------------------------------
  // D
  // ------------------------------------------------------------------------------------------------

  // The address of each source's request, from the master's first beat; a response may come in the
  // cycle of its request.
  addr_t [NumSrc-1:0] addr_d, addr_q;
  always_comb begin
    addr_d = addr_q;
    if (i_chk_slv.a_new) addr_d[slv_req_i.a.source] = slv_req_i.a.address;
  end
  `CHL_FF(addr_q, addr_d, '0)

  chan_d_t     w_q, d_cur;
  cnt_t        d_k_d, d_k_q, d_n;
  int unsigned d_size, d_off;
  addr_t       d_addr;
  logic        slv_d_hs, mst_d_hs, d_data;

  assign slv_d_hs = slv_rsp.d_valid && slv_req_i.d_ready;
  assign mst_d_hs = mst_rsp_i.d_valid && mst_req.d_ready;
  assign d_cur    = (d_k_q == '0) ? mst_rsp_i.d : w_q;
  assign d_data   = d_opcode_has_data(d_cur.opcode);
  assign d_size   = int'(d_cur.size);
  assign d_n      = n_beats(d_data, d_size);
  assign d_addr   = (d_k_q == '0) ? addr_d[d_cur.source] : addr_q[d_cur.source];
  assign d_off    = (base(d_addr, d_size) + int'(d_k_q)) * DataWidth;
  assign d_k_d    = !slv_d_hs ? d_k_q : (d_k_q == d_n - 1) ? '0 : d_k_q + 1;

  `CHL_FF(d_k_q, d_k_d, '0)
  `CHL_FFL(w_q, mst_rsp_i.d, mst_d_hs, '0)

  `CHL_ASSERT(
      d_flow, (slv_rsp.d_valid == ((d_k_q == '0) ? mst_rsp_i.d_valid : 1'b1)) &&
              (mst_req.d_ready == ((d_k_q == '0) && slv_req_i.d_ready)), "a wide D beat is not taken with its first narrow beat, or the rest do not follow"
  )
  `CHL_ASSERT(
      d_beat, !slv_d_hs ||
              ((slv_rsp.d.opcode == d_cur.opcode) && (slv_rsp.d.param == d_cur.param) &&
               (slv_rsp.d.size == d_cur.size) && (slv_rsp.d.source == d_cur.source) &&
               (slv_rsp.d.sink == d_cur.sink) && (slv_rsp.d.denied == d_cur.denied) &&
               (slv_rsp.d.corrupt == d_cur.corrupt)), "a narrow D beat does not keep its wide beat's fields"
  )
  `CHL_ASSERT(d_bytes,
              !(slv_d_hs && d_data) || (slv_rsp.d.data == data_t'(d_cur.data >> (8 * d_off))),
              "a narrow D beat is not the next slice of its wide beat")

  // ------------------------------------------------------------------------------------------------
  // Covers
  // ------------------------------------------------------------------------------------------------

  if (Ratio > 1) begin : gen_covers
    `CHL_COVER(put_burst, mst_a_hs && a_data && (a_n == Ratio))
    `CHL_COVER(get_burst, slv_d_hs && d_data && (d_n == Ratio) && (d_k_q == Ratio - 1))
    `CHL_COVER(small, slv_d_hs && d_data && (d_size <= LgBus) && (base(d_addr, d_size) != 0))
    `CHL_COVER(corrupt, mst_a_hs && a_cor_q && !slv_req_i.a.corrupt)
  end
endmodule
