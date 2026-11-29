// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink upsizer: from a `Cfg.DataWidth`-byte bus to a `MstDataWidth`-byte one. The manager port's
// config is `tl_pkg::tl_upsizer_cfg(Cfg, MstDataWidth)`: the largest size is at least the wider
// bus word. Messages keep their opcode, size, source and address;
// only beats change.
//
// A: narrow data beats are gathered into wide ones, each into the slice its address and beat
// select, and the wide mask is gathered with them. The earlier beats of a wide beat are taken into
// a register; the last goes out with it, so A runs at full rate. A message without data gets the
// wide bus's natural mask.
//
// D: each wide data beat goes out as one narrow beat per active slice, at full rate. Its first
// slice is passed through and the beat taken from the slave, the rest come from a register, since
// the slave may change a beat it has not had accepted (§4.1). A data response has no address, so
// the slice offset of every source's request is kept in a table of `2**Cfg.MstWidth` entries,
// written by each wide A beat; a response in the cycle of its request takes the offset from A.
//
// `MstDataWidth` is a power of two, at least `Cfg.DataWidth`; equal, the upsizer is wires.

`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_upsizer #(
  parameter  tl_pkg::tl_cfg_t Cfg          = tl_pkg::TlDefaultCfg,
  /// Width of the manager port's data bus in bytes.
  parameter  int unsigned     MstDataWidth = 8,
  localparam tl_pkg::tl_cfg_t MstCfg       = tl_pkg::tl_upsizer_cfg(Cfg, MstDataWidth),
  localparam type             slv_req_t    = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t    = `TL_RSP_T(Cfg),
  localparam type             mst_req_t    = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t    = `TL_RSP_T(MstCfg)
) (
  input  logic     clk_i,
  input  logic     rst_ni,
  /// Subordinate port, facing the master.
  input  slv_req_t slv_req_i,
  output slv_rsp_t slv_rsp_o,
  /// Manager port, facing the slave, `MstDataWidth` bytes wide.
  output mst_req_t mst_req_o,
  input  mst_rsp_t mst_rsp_i
);
  import tl_pkg::*;
  `CHL_STATIC_ASSERT(cfg, tl_pkg::tl_cfg_valid(Cfg),
                     "inconsistent Cfg; build it with tl_ul_cfg or tl_uh_cfg")
  `CHL_STATIC_ASSERT(
      mst_data_width, ((1 << $clog2(MstDataWidth)) == MstDataWidth) &&
                          (MstDataWidth >= Cfg.DataWidth), "MstDataWidth must be a power of two, at least Cfg.DataWidth"
  )

  if (MstDataWidth == Cfg.DataWidth) begin : gen_wires
    assign mst_req_o = slv_req_i;
    assign slv_rsp_o = mst_rsp_i;
  end else begin : gen_upsize
    localparam int unsigned LgBus   = $clog2(Cfg.DataWidth);
    localparam int unsigned LgMst   = $clog2(MstDataWidth);
    localparam int unsigned LgRatio = LgMst - LgBus;
    localparam int unsigned Ratio   = 2 ** LgRatio;
    localparam int unsigned NumSrc  = 2 ** Cfg.MstWidth;

    localparam type chan_d_t = `TL_CHAN_D_T(MstCfg);
    // Narrow slices of a wide beat.
    typedef logic [Ratio-1:0][Cfg.DataWidth-1:0] mask_slices_t;
    typedef logic [Ratio-1:0][8*Cfg.DataWidth-1:0] data_slices_t;
    typedef logic [LgRatio-1:0] idx_t;
    typedef logic [MstDataWidth-1:0] mst_mask_t;

    /// Narrow beats per wide beat of a message, minus one.
    function automatic idx_t last_slice(input logic has_data, input int unsigned size);
      if (!has_data || (size <= LgBus)) return '0;
      return idx_t'((1 << (((size < LgMst) ? size : LgMst) - LgBus)) - 1);
    endfunction

    /// Byte lanes of the wide bus used by an aligned access (§4.5).
    function automatic mst_mask_t nat_mask(input int unsigned size, input logic [LgMst-1:0] addr);
      mst_mask_t   m;
      int unsigned s = (size < LgMst) ? size : LgMst;
      for (int unsigned l = 0; l < MstDataWidth; l++) m[l] = ((LgMst'(l) ^ addr) >> s) == '0;
      return m;
    endfunction

    // ----------------------------------------------------------------------------------------------
    // A
    // ----------------------------------------------------------------------------------------------

    data_slices_t a_buf_q, a_data;  // the wide beat gathered so far, and with this beat
    mask_slices_t a_mbuf_q, a_mask;
    idx_t         a_cnt_d, a_cnt_q; // narrow beat of the wide beat
    logic         a_corrupt_d, a_corrupt_q;
    idx_t         a_idx, a_last, a_slice;
    logic         a_done, slv_a_hs, mst_a_hs, a_load;

    assign a_idx    = slv_req_i.a.address[LgMst-1:LgBus];
    assign a_last   = last_slice(a_opcode_has_data(slv_req_i.a.opcode), int'(slv_req_i.a.size));
    assign a_slice  = a_idx + a_cnt_q;
    assign a_done   = (a_cnt_q == a_last);
    assign slv_a_hs = slv_req_i.a_valid && slv_rsp_o.a_ready;
    assign mst_a_hs = mst_req_o.a_valid && mst_rsp_i.a_ready;

    for (genvar j = 0; j < Ratio; j++) begin : gen_a_slice
      assign a_data[j] = (idx_t'(j) == a_slice) ? slv_req_i.a.data : a_buf_q[j];
      // Slices outside the message's are inactive; the others were gathered before this beat.
      assign a_mask[j] = (idx_t'(j) == a_slice) ? slv_req_i.a.mask :
                         ((idx_t'(j) & ~a_last) == (a_idx & ~a_last)) ? a_mbuf_q[j] :
                         '0;
    end

    always_comb begin
      `TL_SET_A(mst_req_o.a, slv_req_i.a)
      mst_req_o.a.data    = a_data;
      mst_req_o.a.mask    = a_opcode_has_data(slv_req_i.a.opcode) ? a_mask :
                            nat_mask(int'(slv_req_i.a.size), slv_req_i.a.address[LgMst-1:0]);
      mst_req_o.a.corrupt = slv_req_i.a.corrupt || a_corrupt_q;
      mst_req_o.a_valid   = slv_req_i.a_valid && a_done;
      // Narrow beats before the last of a wide beat are taken into the register.
      slv_rsp_o.a_ready   = !a_done || mst_rsp_i.a_ready;
    end

    assign a_cnt_d     = !slv_a_hs ? a_cnt_q : a_done ? '0 : a_cnt_q + 1;
    assign a_corrupt_d = !slv_a_hs ? a_corrupt_q : !a_done && mst_req_o.a.corrupt;
    assign a_load      = slv_a_hs && !a_done;
    `CHL_FF(a_cnt_q, a_cnt_d, '0)
    `CHL_FF(a_corrupt_q, a_corrupt_d, 1'b0)
    `CHL_FFL(a_buf_q, a_data, a_load, '0)
    `CHL_FFL(a_mbuf_q, a_mask, a_load, '0)

    // ----------------------------------------------------------------------------------------------
    // Slice offsets
    // ----------------------------------------------------------------------------------------------

    idx_t [NumSrc-1:0] off_d, off_q; // slice offset of each source's request
    idx_t d_off;                     // of the response on D

    always_comb begin
      off_d = off_q;
      if (mst_a_hs) off_d[mst_req_o.a.source] = a_idx;
    end
    `CHL_FF(off_q, off_d, '0)

    assign d_off = (mst_a_hs && (mst_req_o.a.source == mst_rsp_i.d.source)) ? a_idx :
                   off_q[mst_rsp_i.d.source];

    // ----------------------------------------------------------------------------------------------
    // D
    // ----------------------------------------------------------------------------------------------

    chan_d_t      d_q;              // the wide beat being split, after its first slice
    idx_t         d_off_q;          // and its slice offset
    idx_t         d_cnt_d, d_cnt_q; // slice of the wide beat sent next; 0: the slave's beat
    chan_d_t      d_cur;
    data_slices_t d_data;
    idx_t         d_cur_off, d_last, d_slice;
    logic         d_first, slv_d_hs, d_load;

    assign d_first   = (d_cnt_q == '0);
    assign d_cur     = d_first ? mst_rsp_i.d : d_q;
    assign d_cur_off = d_first ? d_off : d_off_q;
    assign d_data    = d_cur.data;
    assign d_last    = last_slice(d_opcode_has_data(d_cur.opcode), int'(d_cur.size));
    // The response's first active slice, then one more per narrow beat.
    assign d_slice   = d_cur_off + d_cnt_q;
    assign slv_d_hs  = slv_rsp_o.d_valid && slv_req_i.d_ready;

    always_comb begin
      `TL_SET_D(slv_rsp_o.d, d_cur)
      slv_rsp_o.d.data  = d_data[d_slice];
      slv_rsp_o.d_valid = d_first ? mst_rsp_i.d_valid : 1'b1;
      mst_req_o.d_ready = d_first && slv_req_i.d_ready;
    end

    assign d_cnt_d = !slv_d_hs ? d_cnt_q : (d_cnt_q == d_last) ? '0 : d_cnt_q + 1;
    assign d_load  = d_first && slv_d_hs;
    `CHL_FF(d_cnt_q, d_cnt_d, '0)
    `CHL_FFL(d_q, mst_rsp_i.d, d_load, '0)
    `CHL_FFL(d_off_q, d_off, d_load, '0)
  end

endmodule
