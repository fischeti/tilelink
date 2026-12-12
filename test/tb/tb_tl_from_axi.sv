// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `tl_from_axi` on a TL-UH and a TL-UL link, in front of a `tl_atomics` and, by address,
// an out-of-order `tl_sim_mem`, a `tl_err_slv` for an error window, and a `tl_comb_slave` that
// answers in the cycle of the request.
//   * Random traffic from `axi_rand_master`: INCR bursts, unaligned and narrow too, WRAP and
//     FIXED bursts, atomics (TL-UH) and atomics the bridge must refuse, two IDs with several
//     transactions in flight on each, random stalls everywhere. The master's checks (data, order
//     per ID, responses) and the TL checker clean. Each kind of burst and atomic is sent, requests
//     on one ID overlap, W beats are offered before their AW, responses come in the cycle of their
//     request, and on TL-UH some messages are bursts.
//   * TL-UH, no stalls: an aligned 8-beat INCR read and write each become one 64-byte message and
//     take one beat per cycle on R and on W.
`include "tilelink/typedef.svh"
`include "tilelink/axi_typedef.svh"

(* astli_test *)
module tb_tl_from_axi;
  import tl_pkg::*;
  import tl_axi_pkg::*;

  // TL-UL: single beats on a 4-byte bus, no atomics, so the bridge refuses them all. TL-UH:
  // messages up to 64 bytes on an 8-byte bus, atomics.
  (* astli_sweep = "UL, UH" *)
  parameter tl_level_e Level = UH;

  localparam bit          Atomics = (Level == UH);
  localparam int unsigned MaxSize = (Level == UH) ? 6 : 2;
  localparam axi_cfg_t    AxiCfg  = axi_cfg(.data_width((Level == UH) ? 8 : 4), .id_width(2));
  localparam tl_cfg_t     Cfg     = tl_from_axi_cfg(AxiCfg, MaxSize, 4, Atomics);
  localparam tl_cfg_t     MemCfg  = tl_atomics_cfg(Cfg);
  `TL_TYPEDEF_ALL(tl, Cfg)
  `TL_TYPEDEF_ALL(mem, MemCfg)
  `TL_AXI_TYPEDEF_ALL(axi, AxiCfg)

  localparam int unsigned     NTxn      = 2000;
  // Requests here are denied: a window of whole messages inside the master's 1 KiB.
  localparam longint unsigned ErrBase   = 'h300;
  localparam longint unsigned ErrBytes  = 'h40;
  // ... and here answered at once: byte lane `l` reads `l`, writes are lost.
  localparam longint unsigned LaneBase  = 'h380;
  localparam longint unsigned LaneBytes = 'h40;

  logic clk, rst_n;
  // 10 ns clock; a run that hangs fails after 1000000 cycles.
  chl_tb_clk_rst #(
    .ResetCycles(4),
    .MaxCycles  (1000000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  int unsigned cyc;
  initial forever @(posedge clk) cyc <= cyc + 1;

  // ------------------------------------------------------------------------------------------------
  // Master, DUT and slaves
  // ------------------------------------------------------------------------------------------------

  axi_req_t       axi_req;
  axi_rsp_t       axi_rsp;
  tl_req_t        req;
  tl_rsp_t        rsp;
  mem_req_t       at_req;
  mem_rsp_t       at_rsp;
  mem_req_t [2:0] dmx_req;
  mem_rsp_t [2:0] dmx_rsp;
  logic           ideal;

  axi_rand_master #(
    .Cfg      (AxiCfg),
    .MaxTxn   (8),
    .NumIds   (2),
    .MaxStall (2),
    .AddrBytes(1024),
    .MaxBeats (16),
    .Atomics  (Atomics),
    .ErrBase  (ErrBase),
    .ErrBytes (ErrBytes),
    .LaneBase (LaneBase),
    .LaneBytes(LaneBytes)
  ) i_mst (
    .clk_i  (clk),
    .rst_ni (rst_n),
    .ideal_i(ideal),
    .req_o  (axi_req),
    .rsp_i  (axi_rsp)
  );

  tl_from_axi #(
    .Cfg     (AxiCfg),
    .MaxSize (MaxSize),
    .NumTags (4),
    .NumWrTxn(4),
    .Atomics (Atomics)
  ) i_dut (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(axi_req),
    .slv_rsp_o(axi_rsp),
    .mst_req_o(req),
    .mst_rsp_i(rsp)
  );

  tl_atomics #(
    .Cfg(Cfg)
  ) i_atomics (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(req),
    .slv_rsp_o(rsp),
    .mst_req_o(at_req),
    .mst_rsp_i(at_rsp)
  );

  // Port 1 is the error window, port 2 the lane window.
  logic [1:0] sel;
  assign sel = ((longint'(at_req.a.address) >= ErrBase) &&
                (longint'(at_req.a.address) < ErrBase + ErrBytes)) ? 2'd1 :
               ((longint'(at_req.a.address) >= LaneBase) &&
                (longint'(at_req.a.address) < LaneBase + LaneBytes)) ? 2'd2 :
               2'd0;

  tl_demux #(
    .Cfg     (MemCfg),
    .NumPorts(3)
  ) i_demux (
    .clk_i         (clk),
    .rst_ni        (rst_n),
    .slv_req_i     (at_req),
    .slv_a_select_i(sel),
    .slv_rsp_o     (at_rsp),
    .mst_reqs_o    (dmx_req),
    .mst_rsps_i    (dmx_rsp)
  );

  tl_sim_mem #(
    .Cfg           (MemCfg),
    .MaxOutstanding(4),
    .OutOfOrder    (1'b1),
    .MaxStall      (3)
  ) i_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .inject_i(1'b0),
    .req_i   (dmx_req[0]),
    .rsp_o   (dmx_rsp[0])
  );

  tl_err_slv #(
    .Cfg(MemCfg)
  ) i_err (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(dmx_req[1]),
    .slv_rsp_o(dmx_rsp[1])
  );

  tl_comb_slave #(
    .Cfg(MemCfg)
  ) i_comb (
    .clk_i (clk),
    .rst_ni(rst_n),
    .req_i (dmx_req[2]),
    .rsp_o (dmx_rsp[2])
  );

  // Fatal(0) so the test can count violations.
  tl_assert #(
    .Cfg  (Cfg),
    .Fatal(1'b0)
  ) i_chk (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(req),
    .tl_rsp_i(rsp)
  );

  // ------------------------------------------------------------------------------------------------
  // Counters
  // ------------------------------------------------------------------------------------------------

  int unsigned n_msgs, n_bursts; // TL messages, and those of more than one beat
  int unsigned n_conc;           // responses in the cycle of their request
  int unsigned a_left;
  initial forever @(posedge clk) begin
    if (rst_n && req.a_valid && rsp.a_ready) begin
      if (a_left == 0) begin
        automatic int unsigned nb = tl_num_beats(1'b1, int'(req.a.size), Cfg.DataWidth);
        n_msgs <= n_msgs + 1;
        if (nb > 1) n_bursts <= n_bursts + 1;
        if (rsp.d_valid && (rsp.d.source == req.a.source)) n_conc <= n_conc + 1;
        a_left <= a_opcode_has_data(req.a.opcode) ? nb - 1 : 0;
      end else begin
        a_left <= a_left - 1;
      end
    end
  end

  // Throughput probe: TL messages, and the first and last R and W beat.
  bit          probe;
  int unsigned n_msg_probe, n_r_probe, n_w_probe, r_first, r_last, w_first, w_last;
  initial forever @(posedge clk) begin
    if (!probe) begin
      n_msg_probe <= 0;
      n_r_probe   <= 0;
      n_w_probe   <= 0;
    end else begin
      if (req.a_valid && rsp.a_ready && (a_left == 0)) n_msg_probe <= n_msg_probe + 1;
      if (axi_rsp.r_valid && axi_req.r_ready) begin
        if (n_r_probe == 0) r_first <= cyc;
        r_last    <= cyc;
        n_r_probe <= n_r_probe + 1;
      end
      if (axi_req.w_valid && axi_rsp.w_ready) begin
        if (n_w_probe == 0) w_first <= cyc;
        w_last    <= cyc;
        n_w_probe <= n_w_probe + 1;
      end
    end
  end

  initial begin
    ideal = 1'b0;
    probe = 1'b0;
    wait (rst_n);
    @(posedge clk);

    // ---- random traffic ----
    i_mst.run(NTxn); // returns after the last response
    repeat (20) @(posedge clk);

    assert (i_chk.n_violations == 0)
      else $error("%0d random transactions -> TL checker: %0d violations", NTxn,
                  i_chk.n_violations);
    assert ((i_mst.n_reads + i_mst.n_writes + i_mst.n_atops == NTxn) &&
            (i_mst.n_reads > 0) &&
            (i_mst.n_writes > 0) &&
            (i_mst.n_atops > 0) &&
            (i_mst.n_refused > 0) &&
            (i_mst.n_err > i_mst.n_refused))
      else $error("%0d reads, %0d writes, %0d atomics, %0d refused, %0d with SLVERR", i_mst.n_reads,
                  i_mst.n_writes, i_mst.n_atops, i_mst.n_refused, i_mst.n_err);
    assert ((i_mst.n_incr > 0) &&
            (i_mst.n_wrap > 0) &&
            (i_mst.n_fixed > 0) &&
            (i_mst.n_narrow > 0) &&
            (i_mst.n_unaligned > 0))
      else $error("bursts: %0d INCR, %0d WRAP, %0d FIXED, %0d narrow, %0d unaligned", i_mst.n_incr,
                  i_mst.n_wrap, i_mst.n_fixed, i_mst.n_narrow, i_mst.n_unaligned);
    assert ((i_mst.n_same_id > 0) &&
            (i_mst.n_w_first > 0) &&
            (n_conc > 0) &&
            ((Level == UL) || (n_bursts > 0)))
      else $error(
          "%0d requests on an ID in flight, %0d W offered before AW, %0d at once, %0d TL bursts",
          i_mst.n_same_id, i_mst.n_w_first, n_conc, n_bursts
      );

    if (Level == UH) begin
      // ---- throughput: no stalls, no backpressure ----
      ideal = 1'b1;
      @(posedge clk);
      probe = 1'b1;
      i_mst.push_incr(1'b0, '0, 32'h40, 8'd7, 3'(Level == UH ? 3 : 2));
      i_mst.drain();
      repeat (2) @(posedge clk);
      assert ((n_msg_probe == 1) && (n_r_probe == 8) && (r_last - r_first == 7))
        else $error("8-beat read, no stalls: %0d messages, %0d R beats in %0d cycles", n_msg_probe,
                    n_r_probe, r_last - r_first + 1);
      probe = 1'b0;
      @(posedge clk);
      probe = 1'b1;
      i_mst.push_incr(1'b1, '0, 32'h80, 8'd7, 3'(Level == UH ? 3 : 2));
      i_mst.drain();
      repeat (2) @(posedge clk);
      assert ((n_msg_probe == 1) && (n_w_probe == 8) && (w_last - w_first == 7))
        else $error("8-beat write, no stalls: %0d messages, %0d W beats in %0d cycles", n_msg_probe,
                    n_w_probe, w_last - w_first + 1);
      probe = 1'b0;
      assert (i_chk.n_violations == 0)
        else $error("bursts -> TL checker: %0d violations", i_chk.n_violations);
    end

    $finish;
  end
endmodule
