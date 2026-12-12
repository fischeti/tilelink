// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Proof harness for `tl_atomics`, for `just formal`: one adapter under every master and slave that
// keep to the protocol, which `tl_assert` assumes on both links, while it checks the adapter's side
// of each. The manager port's checker has no atomics, so none reaches the slave.
//
// The harness follows each atomic from the subordinate port: the Get's data on the manager port
// is its old value. The Put of a one-beat atomic carries, in the atomic's bytes, the result of a
// reference ALU that works on the operand at its own width, with sign extension for MIN and MAX;
// it keeps the atomic's address, size and mask. The master gets the old value back. A denied or
// corrupt Get gets no Put and passes its `denied` and `corrupt` on; an atomic larger than a beat
// comes back denied and corrupt. The covers show every operation's Put, MIN and MINU disagreeing,
// an add carrying out of its bytes, a denied Get, and a large atomic.

`include "tilelink/typedef.svh"
`include "chlotzli/assertions.svh"
`include "chlotzli/registers.svh"

module fv_tl_atomics #(
  parameter  int unsigned DataWidth  = 4,
  /// Largest atomic, log2 bytes; -1 for the link's `MaxSize`.
  parameter  int          AtomicSize = -1,
  parameter  int unsigned MstWidth   = 1,
  localparam tl_pkg::tl_cfg_t Cfg    = tl_pkg::tl_uh_cfg(
      .data_width(DataWidth), .max_size($clog2(DataWidth) + 1), .addr_width(6),
      .mst_width(MstWidth), .atomic_size(AtomicSize)
  ),
  localparam tl_pkg::tl_cfg_t MstCfg = tl_pkg::tl_atomics_cfg(Cfg),
  localparam type             req_t  = `TL_REQ_T(Cfg),
  localparam type             rsp_t  = `TL_RSP_T(Cfg)
) (
  input logic clk_i,
  input logic rst_ni,
  input req_t slv_req_i,
  input rsp_t mst_rsp_i
);
  import tl_pkg::*;

  localparam int unsigned W = 8 * DataWidth;

  typedef logic [W-1:0] word_t;
  typedef logic [2:0] param_t;
  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)

  rsp_t slv_rsp;
  req_t mst_req;

  tl_atomics #(
    .Cfg(Cfg)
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

  /// The bits of an atomic of `size` at the bottom of a word.
  function automatic word_t low_bits(input size_t size);
    return (int'(size) >= $clog2(DataWidth)) ? '1 : ~(word_t'('1) << (8 << size));
  endfunction

  /// `x`, a value of `size` at the bottom of a word, sign-extended to the word.
  function automatic word_t sext(input word_t x, input size_t size);
    int unsigned n = 8 << size;
    return (n >= W) ? x : (x[n-1] ? (x | ~low_bits(size)) : (x & low_bits(size)));
  endfunction

  /// The result of an atomic of `size` from its operand `a` and the old value `b`, both at the
  /// bottom of a word.
  function automatic word_t alu(
    input a_opcode_e op,
    input param_t    param,
    input size_t     size,
    input word_t     a,
    input word_t     b
  );
    if (op == LogicalData) begin
      unique case (logic_param_e'(param))
        LogicXor: return a ^ b;
        LogicOr: return a | b;
        LogicAnd: return a & b;
        default: return a;
      endcase
    end
    unique case (arith_param_e'(param))
      ArithMin: return ($signed(sext(a, size)) < $signed(sext(b, size))) ? a : b;
      ArithMax: return ($signed(sext(a, size)) < $signed(sext(b, size))) ? b : a;
      ArithMinU: return ((a & low_bits(size)) < (b & low_bits(size))) ? a : b;
      ArithMaxU: return ((a & low_bits(size)) < (b & low_bits(size))) ? b : a;
      default: return a + b;
    endcase
  endfunction

  // The atomic in progress, from its first beat on the subordinate port until its response there.
  logic      act_d, act_q, got_d, got_q, large_q, get_denied_q, get_corrupt_q, skip;
  a_opcode_e op_q;
  param_t    param_q;
  size_t     size_q;
  addr_t     addr_q;
  mask_t     mask_q;
  source_t   src_q;
  word_t     opnd_q, old_q;

  logic  start, start_large, get_hs, done;
  word_t shift, start_opnd, get_old;
  assign start       = i_chk_slv.a_new && a_opcode_is_atomic(slv_req_i.a.opcode);
  assign shift       = word_t'(8 * (int'(addr_q) % DataWidth));
  assign start_opnd  = slv_req_i.a.data >> (8 * (int'(slv_req_i.a.address) % DataWidth));
  assign start_large = (int'(slv_req_i.a.size) > $clog2(DataWidth));
  assign get_old     = mst_rsp_i.d.data >> shift;
  assign get_hs      = act_q &&
                       !got_q &&
                       !large_q &&
                       mst_rsp_i.d_valid &&
                       mst_req.d_ready &&
                       (mst_rsp_i.d.source == src_q) &&
                       (mst_rsp_i.d.opcode == AccessAckData);
  assign done        = act_q && i_chk_slv.d_done && (i_chk_slv.d_done_src == src_q);

  assign act_d = start || (act_q && !done);
  assign got_d = !start && (got_q || get_hs);
  assign skip  = get_denied_q || get_corrupt_q;

  `CHL_FF(act_q, act_d, 1'b0)
  `CHL_FF(got_q, got_d, 1'b0)
  `CHL_FFL(op_q, slv_req_i.a.opcode, start, PutFullData)
  `CHL_FFL(param_q, slv_req_i.a.param, start, '0)
  `CHL_FFL(size_q, slv_req_i.a.size, start, '0)
  `CHL_FFL(addr_q, slv_req_i.a.address, start, '0)
  `CHL_FFL(mask_q, slv_req_i.a.mask, start, '0)
  `CHL_FFL(src_q, slv_req_i.a.source, start, '0)
  `CHL_FFL(opnd_q, start_opnd, start, '0)
  `CHL_FFL(large_q, start_large, start, 1'b0)
  `CHL_FFL(old_q, get_old, get_hs, '0)
  `CHL_FFL(get_denied_q, mst_rsp_i.d.denied, get_hs, 1'b0)
  `CHL_FFL(get_corrupt_q, mst_rsp_i.d.corrupt, get_hs, 1'b0)

  // The Put of the atomic: the only request from its source taken on the manager port after the
  // Get. A beat on offer is not a request yet: the master may offer one on the atomic's source.
  logic  put;
  word_t result;
  assign put    = act_q &&
                  got_q &&
                  mst_req.a_valid &&
                  mst_rsp_i.a_ready &&
                  (mst_req.a.source == src_q);
  assign result = alu(op_q, param_q, size_q, opnd_q, old_q);

  `CHL_ASSERT(put_skipped, !put || !skip, "a Put after a denied or corrupt Get")
  `CHL_ASSERT(
      put_message, !put || ((mst_req.a.opcode == PutFullData) && (mst_req.a.size == size_q) &&
                            (mst_req.a.address == addr_q) && (mst_req.a.mask == mask_q)), "the Put of an atomic is not a PutFullData of its bytes"
  )
  `CHL_ASSERT(put_data, !put || ((((mst_req.a.data >> shift) ^ result) & low_bits(size_q)) == '0),
              "the Put of an atomic does not carry the result of its operation")

  // The master's response.
  logic rsp;
  assign rsp = act_q && slv_rsp.d_valid && (slv_rsp.d.source == src_q);

  `CHL_ASSERT(rsp_large, !(rsp && large_q) || (slv_rsp.d.denied && slv_rsp.d.corrupt),
              "an atomic larger than a beat is not denied")
  `CHL_ASSERT(
      rsp_get, !(rsp && !large_q) ||
               (got_q && (slv_rsp.d.opcode == AccessAckData) &&
                (!get_denied_q || slv_rsp.d.denied) &&
                (slv_rsp.d.corrupt == (get_denied_q || get_corrupt_q || slv_rsp.d.denied))), "the response of an atomic comes before its Get's, or loses its denied or corrupt"
  )
  `CHL_ASSERT(
      rsp_old, !(rsp && !large_q) ||
               ((((slv_rsp.d.data >> shift) ^ old_q) & low_bits(size_q)) == '0), "the response of an atomic does not carry the old value"
  )

  // Covers: every operation's Put, the sign, a carry, the error paths.
  for (genvar p = 0; p < 5; p++) begin : gen_arith
    `CHL_COVER(put, put && (op_q == ArithmeticData) && (param_q == param_t'(p)))
  end
  for (genvar p = 0; p < 4; p++) begin : gen_logic
    `CHL_COVER(put, put && (op_q == LogicalData) && (param_q == param_t'(p)))
  end
  `CHL_COVER(sign, put && (op_q == ArithmeticData) && (param_q == ArithMin) &&
                   (int'(size_q) < $clog2(DataWidth)) &&
                   (alu(ArithmeticData, ArithMin, size_q, opnd_q, old_q) !=
                    alu(ArithmeticData, ArithMinU, size_q, opnd_q, old_q)))
  `CHL_COVER(carry, put && (op_q == ArithmeticData) && (param_q == ArithAdd) &&
                    (int'(size_q) < $clog2(DataWidth)) &&
                    ((((opnd_q & low_bits(size_q)) + (old_q & low_bits(size_q))) &
                      ~low_bits(size_q)) != '0))
  `CHL_COVER(get_denied, rsp && got_q && get_denied_q && slv_req_i.d_ready)
  if (Cfg.AtomicSize > $clog2(DataWidth)) begin : gen_large
    `CHL_COVER(large, rsp && large_q && slv_req_i.d_ready)
  end
endmodule
