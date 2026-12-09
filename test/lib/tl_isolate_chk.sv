// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

`include "tilelink/typedef.svh"

// Checks one `tl_isolate` from its ports, for tb_tl_isolate:
//   * out of reset it is isolated, and `isolated` changes only to the `isolate` of the cycle before,
//   * a new message starts on the manager port only while neither is high,
//   * while isolated, nothing is in flight on the manager port and its outputs are zero; without
//     `Terminate`, the subordinate port takes and sends nothing,
//   * otherwise the ports pass beats through in the same cycle.
// Coverage: `n_isolations` times isolated, `n_aborts` an `isolate` dropped before that, `n_drains`
// cycles waiting for messages in flight, `n_early` for an A burst whose response is already in,
// `n_held` cycles a request waits while isolated, `n_denied` responses sent while isolated.
module tl_isolate_chk #(
  parameter  tl_pkg::tl_cfg_t Cfg = tl_pkg::TlDefaultCfg,
  parameter  bit  Terminate = 1'b0,
  localparam type req_t     = `TL_REQ_T(Cfg),
  localparam type rsp_t     = `TL_RSP_T(Cfg)
) (
  input logic clk_i,
  input logic rst_ni,
  input logic isolate_i,
  input logic isolated_i,
  /// The subordinate port.
  input req_t slv_req_i,
  input rsp_t slv_rsp_i,
  /// The manager port, as the module sees it.
  input req_t mst_req_i,
  input rsp_t mst_rsp_i
);
  import tl_pkg::*;

  int unsigned n_isolations, n_aborts, n_drains, n_early, n_held, n_denied;

  int unsigned mst_out;        // messages on the manager port, from first A beat to last D beat
  int unsigned a_left, d_left; // beats left of its A and D messages
  int unsigned slv_d_left;     // beats left of the subordinate port's D message
  logic        was_rst, isolate_q, isolated_q;

  initial forever @(posedge clk_i) begin
    if (rst_ni) begin
      assert (was_rst || isolated_i) else $error("not isolated out of reset");
      // `isolated` follows `isolate` only.
      if (was_rst && (isolated_i != isolated_q)) begin
        assert (isolated_i == isolate_q)
          else $error("isolated changed to %0b, but isolate was %0b", isolated_i, isolate_q);
        if (isolated_i) n_isolations++;
      end
      if (was_rst && isolate_q && !isolate_i && !isolated_q) n_aborts++;

      if (isolated_i) begin
        assert (mst_req_i == '0) else $error("manager port outputs not zero while isolated");
        assert ((mst_out == 0) && (a_left == 0))
          else $error("isolated with %0d messages in flight, %0d A beats left", mst_out, a_left);
        if (!Terminate) begin
          assert (!slv_rsp_i.a_ready && !slv_rsp_i.d_valid)
            else $error("subordinate port takes or answers a request while isolated");
          if (slv_req_i.a_valid) n_held++;
        end
      end else begin
        assert ((mst_req_i.a == slv_req_i.a) &&
                (mst_req_i.d_ready == slv_req_i.d_ready) &&
                (slv_rsp_i.d_valid == mst_rsp_i.d_valid) &&
                (!mst_rsp_i.d_valid || (slv_rsp_i.d == mst_rsp_i.d)))
          else $error("beats not passed through while not isolated");
        assert (!mst_req_i.a_valid || slv_req_i.a_valid)
          else $error("A beat on the manager port without one on the subordinate port");
        assert ((slv_req_i.a_valid && slv_rsp_i.a_ready) ==
                (mst_req_i.a_valid && mst_rsp_i.a_ready))
          else $error("A beat taken on only one port");
      end

      if (isolate_i && !isolated_i) begin
        if (mst_out != 0) n_drains++;
        if ((mst_out == 0) && (a_left != 0)) n_early++;
      end

      // Messages on the manager port; a response may come with its first A beat.
      if (mst_req_i.a_valid && mst_rsp_i.a_ready) begin
        if (a_left == 0) begin
          assert (!isolate_i && !isolated_i)
            else $error("new message on the manager port while isolate or isolated is high");
          a_left = tl_num_beats(a_opcode_has_data(mst_req_i.a.opcode), int'(mst_req_i.a.size),
                                Cfg.DataWidth);
          mst_out++;
        end
        a_left--;
      end
      if (mst_rsp_i.d_valid && mst_req_i.d_ready) begin
        if (d_left == 0) d_left = tl_num_beats(d_opcode_has_data(mst_rsp_i.d.opcode),
                                               int'(mst_rsp_i.d.size), Cfg.DataWidth);
        d_left--;
        if (d_left == 0) mst_out--;
      end

      if (slv_rsp_i.d_valid && slv_req_i.d_ready) begin
        if (slv_d_left == 0) begin
          slv_d_left = tl_num_beats(d_opcode_has_data(slv_rsp_i.d.opcode), int'(slv_rsp_i.d.size),
                                    Cfg.DataWidth);
          if (isolated_i) n_denied++;
        end
        slv_d_left--;
      end
    end
    was_rst    = rst_ni;
    isolate_q  = isolate_i;
    isolated_q = isolated_i;
  end
endmodule
