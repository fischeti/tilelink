// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink downsizer: from a `Cfg.DataWidth`-byte bus to a `MstDataWidth`-byte one. The manager
// port's config is `tl_pkg::tl_downsizer_cfg(Cfg, MstDataWidth)`: a message larger than the narrow
// bus becomes a burst there, so a link without bursts gets them. Put `tl_uh_to_ul` behind it for a
// TL-UL slave. Messages keep their opcode, size, source and address; only beats change.
//
// A: each wide data beat goes out as one narrow beat per active narrow slice, at full rate. Its
// first slice is passed through and the beat taken from the master, the rest come from a register,
// since the master may change a beat it has not had accepted (§4.1).
//
// D: narrow data beats are gathered into wide ones. Each narrow beat is copied into every wide slice
// it may belong to, so the active lanes are right without knowing the address. A wide beat is
// corrupt if any of its narrow beats is. Messages without data pass through.
//
// `MstDataWidth` is a power of two, at most `Cfg.DataWidth`; equal, the downsizer is wires.

`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "chlotzli/registers.svh"
`include "chlotzli/assertions.svh"

module tl_downsizer #(
  parameter  tl_pkg::tl_cfg_t Cfg          = tl_pkg::TlDefaultCfg,
  /// Width of the manager port's data bus in bytes.
  parameter  int unsigned     MstDataWidth = 2,
  localparam tl_pkg::tl_cfg_t MstCfg       = tl_pkg::tl_downsizer_cfg(Cfg, MstDataWidth),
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
      mst_data_width, (MstDataWidth > 0) && ((1 << $clog2(MstDataWidth)) == MstDataWidth) &&
                          (MstDataWidth <= Cfg.DataWidth), "MstDataWidth must be a power of two, at most Cfg.DataWidth"
  )

  if (MstDataWidth == Cfg.DataWidth) begin : gen_wires
    assign mst_req_o = slv_req_i;
    assign slv_rsp_o = mst_rsp_i;
  end else begin : gen_downsize
    localparam int unsigned LgBus   = $clog2(Cfg.DataWidth);
    localparam int unsigned LgMst   = $clog2(MstDataWidth);
    localparam int unsigned LgRatio = LgBus - LgMst;
    localparam int unsigned Ratio   = 2 ** LgRatio;

    localparam type chan_a_t = `TL_CHAN_A_T(Cfg);
    // Narrow slices of a wide beat.
    typedef logic [Ratio-1:0][MstDataWidth-1:0] mask_slices_t;
    typedef logic [Ratio-1:0][8*MstDataWidth-1:0] data_slices_t;
    typedef logic [LgRatio-1:0] idx_t;

    /// Narrow beats per wide beat of a message, minus one.
    function automatic idx_t last_slice(input logic has_data, input int unsigned size);
      if (!has_data || (size <= LgMst)) return '0;
      return idx_t'((1 << (((size < LgBus) ? size : LgBus) - LgMst)) - 1);
    endfunction

    // ----------------------------------------------------------------------------------------------
    // A
    // ----------------------------------------------------------------------------------------------

    chan_a_t      a_q;              // the wide beat being split, after its first slice
    idx_t         a_cnt_d, a_cnt_q; // slice of the wide beat sent next; 0: the master's beat
    chan_a_t      a_cur;
    mask_slices_t a_mask;
    data_slices_t a_data;
    idx_t         a_idx, a_last;
    logic         a_first, mst_a_hs, a_load;

    assign a_first  = (a_cnt_q == '0);
    assign a_cur    = a_first ? slv_req_i.a : a_q;
    assign a_mask   = a_cur.mask;
    assign a_data   = a_cur.data;
    assign a_last   = last_slice(a_opcode_has_data(a_cur.opcode), int'(a_cur.size));
    // The message's first active slice, then one more per narrow beat.
    assign a_idx    = a_cur.address[LgBus-1:LgMst] + a_cnt_q;
    assign mst_a_hs = mst_req_o.a_valid && mst_rsp_i.a_ready;

    always_comb begin
      `TL_SET_A(mst_req_o.a, a_cur)
      mst_req_o.a.mask  = a_mask[a_idx];
      mst_req_o.a.data  = a_data[a_idx];
      mst_req_o.a_valid = a_first ? slv_req_i.a_valid : 1'b1;
      slv_rsp_o.a_ready = a_first && mst_rsp_i.a_ready;
    end

    assign a_cnt_d = !mst_a_hs ? a_cnt_q : (a_cnt_q == a_last) ? '0 : a_cnt_q + 1;
    `CHL_FF(a_cnt_q, a_cnt_d, '0)
    assign a_load = a_first && mst_a_hs;
    `CHL_FFL(a_q, slv_req_i.a, a_load, '0)

    // ----------------------------------------------------------------------------------------------
    // D
    // ----------------------------------------------------------------------------------------------

    data_slices_t d_buf_q;          // the wide beat gathered so far
    idx_t         d_cnt_d, d_cnt_q; // narrow beat of the wide beat
    logic         d_corrupt_d, d_corrupt_q;
    data_slices_t d_data;
    idx_t         d_last;
    logic         d_done, mst_d_hs, d_load;

    assign d_last   = last_slice(d_opcode_has_data(mst_rsp_i.d.opcode), int'(mst_rsp_i.d.size));
    assign d_done   = (d_cnt_q == d_last);
    assign mst_d_hs = mst_rsp_i.d_valid && mst_req_o.d_ready;

    // Narrow beat `k` of a group of `n` belongs in the wide slices `j` with `j mod n == k`.
    for (genvar j = 0; j < Ratio; j++) begin : gen_d_slice
      assign d_data[j] = ((idx_t'(j) & d_last) == d_cnt_q) ? mst_rsp_i.d.data : d_buf_q[j];
    end

    always_comb begin
      `TL_SET_D(slv_rsp_o.d, mst_rsp_i.d)
      slv_rsp_o.d.data    = d_data;
      slv_rsp_o.d.corrupt = mst_rsp_i.d.corrupt || d_corrupt_q;
      slv_rsp_o.d_valid   = mst_rsp_i.d_valid && d_done;
      // Narrow beats before the last of a wide beat are taken into the register.
      mst_req_o.d_ready   = !d_done || slv_req_i.d_ready;
    end

    assign d_cnt_d     = !mst_d_hs ? d_cnt_q : d_done ? '0 : d_cnt_q + 1;
    assign d_corrupt_d = !mst_d_hs ? d_corrupt_q : !d_done && slv_rsp_o.d.corrupt;
    `CHL_FF(d_cnt_q, d_cnt_d, '0)
    `CHL_FF(d_corrupt_q, d_corrupt_d, 1'b0)
    assign d_load = mst_d_hs && !d_done;
    `CHL_FFL(d_buf_q, d_data, d_load, '0)
  end

endmodule
