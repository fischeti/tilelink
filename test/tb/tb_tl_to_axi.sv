// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `tl_to_axi` in front of `axi_mem_model`, on a TL-UH and a TL-UL link.
//   * Random traffic (TL-UH: all opcodes, bursts up to 8 beats, atomics up to 8 bytes), every
//     source in flight, random stalls on every AXI channel, responses of different IDs out of
//     order and their R beats interleaved, random D backpressure: scoreboard, TL checker and the
//     model's AXI checks clean. Requests to the model's error window are denied. Each atomic is
//     done on the AXI side, W beats overtake their AW, responses are reordered, several reads are
//     in flight on their one ID, and atomic R beats come inside read bursts.
//   * TL-UH, no stalls: an 8-beat Get and an 8-beat Put each take one beat per cycle, and the
//     first AXI beat goes out in the cycle of the first A beat.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "tilelink/axi_typedef.svh"

(* astli_test *)
module tb_tl_to_axi;
  import tl_pkg::*;
  import tl_test_pkg::*;

  // TL-UL: single beats on a 4-byte bus. TL-UH: 64-byte bursts on an 8-byte bus, atomics up to a
  // bus word.
  (* astli_sweep = "UL, UH" *)
  parameter tl_level_e Level = UH;

  localparam tl_cfg_t Cfg = (Level == UL) ? tl_ul_cfg(.data_width(4), .mst_width(3)) :
                            tl_uh_cfg(.data_width(8), .max_size(6), .mst_width(3), .atomic_size(3));
  localparam tl_axi_pkg::axi_cfg_t AxiCfg = tl_axi_pkg::tl_to_axi_cfg(Cfg);
  `TL_TYPEDEF_ALL(tl, Cfg)
  `TL_AXI_TYPEDEF_ALL(axi, AxiCfg)

  localparam time             TA       = 2ns; // drive delay
  localparam time             TT       = 8ns; // sample delay
  localparam int unsigned     NTxn     = 2000;
  // Requests here are denied: a window of whole messages inside the master's 1 KiB.
  localparam longint unsigned ErrBase  = 'h300;
  localparam longint unsigned ErrBytes = 'h40;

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
  // DUT and memory
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(Cfg)
  ) bus (
    .clk_i(clk)
  );

  tl_req_t  req;
  tl_rsp_t  rsp;
  axi_req_t axi_req;
  axi_rsp_t axi_rsp;
  logic     ideal;
  `TL_ASSIGN_TO_REQ(req, bus)
  `TL_ASSIGN_FROM_RESP(bus, rsp)

  tl_to_axi #(
    .Cfg(Cfg)
  ) i_dut (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(req),
    .slv_rsp_o(rsp),
    .mst_req_o(axi_req),
    .mst_rsp_i(axi_rsp)
  );

  axi_mem_model #(
    .Cfg       (AxiCfg),
    .MaxStall  (2),
    .OutOfOrder(1'b1),
    .ErrBase   (ErrBase),
    .ErrBytes  (ErrBytes)
  ) i_mem (
    .clk_i  (clk),
    .rst_ni (rst_n),
    .ideal_i(ideal),
    .req_i  (axi_req),
    .rsp_o  (axi_rsp)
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

  int unsigned n_op[8]; // A messages per opcode
  int unsigned a_left;
  initial forever @(posedge clk) begin
    if (rst_n && req.a_valid && rsp.a_ready) begin
      if (a_left == 0) begin
        n_op[req.a.opcode] <= n_op[req.a.opcode] + 1;
        a_left <= tl_num_beats(a_opcode_has_data(req.a.opcode), int'(req.a.size), Cfg.DataWidth) -
                  1;
      end else begin
        a_left <= a_left - 1;
      end
    end
  end

  // Throughput probe: first and last handshake on A and D, first AXI request.
  bit          probe;
  int unsigned a_first, a_last, d_first, d_last, ax_first, n_a_probe, n_d_probe, n_ax_probe;
  initial forever @(posedge clk) begin
    if (!probe) begin
      n_a_probe  <= 0;
      n_d_probe  <= 0;
      n_ax_probe <= 0;
    end else begin
      if (req.a_valid && rsp.a_ready) begin
        if (n_a_probe == 0) a_first <= cyc;
        a_last    <= cyc;
        n_a_probe <= n_a_probe + 1;
      end
      if (rsp.d_valid && req.d_ready) begin
        if (n_d_probe == 0) d_first <= cyc;
        d_last    <= cyc;
        n_d_probe <= n_d_probe + 1;
      end
      if ((axi_req.ar_valid && axi_rsp.ar_ready) || (axi_req.aw_valid && axi_rsp.aw_ready)) begin
        if (n_ax_probe == 0) ax_first <= cyc;
        n_ax_probe <= n_ax_probe + 1;
      end
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Agents
  // ------------------------------------------------------------------------------------------------

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;

  /// Requests to the error window must be denied.
  class axi_scoreboard extends tl_scoreboard #(.Cfg(Cfg));
    function new(mailbox #(a_beat_t) a_mbx, mailbox #(d_beat_t) d_mbx);
      super.new(a_mbx, d_mbx);
    endfunction
    virtual function bit expect_denied(input a_beat_t a0);
      return (a0.opcode != Intent) &&
             (longint'(a0.address) >= ErrBase) &&
             (longint'(a0.address) < ErrBase + ErrBytes);
    endfunction
  endclass

  // All opcodes, bursts up to 8 beats, every source, no overlap in flight, random D backpressure.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MaxBurstBeats(8),
                           .AddrSpaceBytes(1024), .MaxOutstanding(8), .NoAddrOverlap(1'b1),
                           .MaxDStall(3)) master_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;

  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;
  master_t            mst;
  monitor_t           mon;
  axi_scoreboard      sb;

  /// Send one 8-beat request on a quiet bus with no stalls.
  task automatic burst(input a_opcode_e op);
    automatic a_beat_t b = new;
    b.opcode  = op;
    b.size    = tl_size_t'(6); // 64 bytes: 8 beats
    b.source  = '0;
    b.address = 32'h0000_0040;
    b.mask    = '1;
    b.data    = 64'h1234_5678_9abc_def0;
    @(posedge clk); // probe low for a cycle: reset its counters
    probe = 1'b1;
    mst.send_directed(b); // returns after the response
    repeat (2) @(posedge clk);
    probe = 1'b0;
  endtask

  initial begin
    a_mbx = new();
    d_mbx = new();
    mst   = new(bus);
    mon   = new(bus, a_mbx, d_mbx);
    sb    = new(a_mbx, d_mbx);
    mst.reset();
    ideal = 1'b0;
    probe = 1'b0;
    wait (rst_n);
    @(posedge clk);

    mon.monitor();
    fork
      sb.run();
    join_none
    ;

    // ---- random traffic ----
    mst.run(NTxn); // returns after the last response
    repeat (20) @(posedge clk);

    assert ((sb.n_errors == 0) &&
            (sb.n_msgs == NTxn) &&
            (sb.n_pending() == 0) &&
            (i_chk.n_violations == 0))
      else $error("%0d random messages -> scoreboard + checker clean: %0d errors, %0d violations",
                  NTxn, sb.n_errors, i_chk.n_violations);
    assert ((n_op[Get] > 0) &&
            (n_op[PutFullData] > 0) &&
            (n_op[PutPartialData] > 0) &&
            ((Level == UL) ||
             ((n_op[ArithmeticData] > 0) && (n_op[LogicalData] > 0) && (n_op[Intent] > 0))))
      else $error(
          "opcodes sent: Get %0d, PutFull %0d, PutPartial %0d, Arith %0d, Logic %0d, Intent %0d",
          n_op[Get], n_op[PutFullData], n_op[PutPartialData], n_op[ArithmeticData],
          n_op[LogicalData], n_op[Intent]
      );
    assert ((i_mem.n_reads + i_mem.n_writes + i_mem.n_atops == NTxn - n_op[Intent]) &&
            (i_mem.n_atops == n_op[ArithmeticData] + n_op[LogicalData]))
      else $error("AXI transactions: %0d reads, %0d writes, %0d atomics for %0d messages",
                  i_mem.n_reads, i_mem.n_writes, i_mem.n_atops, NTxn);
    assert ((i_mem.n_errors > 0) &&
            (i_mem.n_w_first > 0) &&
            (i_mem.n_reordered > 0) &&
            (i_mem.n_same_id > 0) &&
            ((Level == UL) || (i_mem.n_atop_mid > 0)))
      else $error(
          "%0d denied, %0d W before AW, %0d reordered, %0d on a busy ID, %0d atomic R inside a burst",
          i_mem.n_errors, i_mem.n_w_first, i_mem.n_reordered, i_mem.n_same_id, i_mem.n_atop_mid
      );

    if (Level == UH) begin
      // ---- throughput: no stalls, no backpressure ----
      ideal           = 1'b1;
      mst.max_d_stall = 0;
      burst(Get);
      assert ((n_d_probe == 8) && (d_last - d_first == 7) && (ax_first == a_first))
        else $error("8-beat Get, no stalls: %0d D beats in %0d cycles, AR %0d cycles after A",
                    n_d_probe, d_last - d_first + 1, ax_first - a_first);
      burst(PutFullData);
      assert ((n_a_probe == 8) && (a_last - a_first == 7) && (ax_first == a_first))
        else $error("8-beat Put, no stalls: %0d A beats in %0d cycles, AW %0d cycles after A",
                    n_a_probe, a_last - a_first + 1, ax_first - a_first);
      assert ((sb.n_errors == 0) && (i_chk.n_violations == 0))
        else $error("bursts -> scoreboard + checker clean: %0d errors, %0d violations", sb.n_errors,
                    i_chk.n_violations);
    end

    $finish;
  end
endmodule
