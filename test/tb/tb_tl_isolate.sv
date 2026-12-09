// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `tl_isolate`, with and without `Terminate`, on TL-UL and TL-UH (one point each). Two
// modules, each with a random master and `isolate` raised and dropped at random, at times again
// before `isolated` follows. While isolated, the slave's response is replaced by random bits.
//   * On an out-of-order `tl_sim_mem`, with a scoreboard: data correct, and a request comes back
//     denied exactly if it was taken while isolated, which only `Terminate` does.
//   * On `tl_comb_slave`, which answers in the cycle of the request and acks a Put burst on its
//     first beat: checkers silent, isolated only once the burst is in (TL-UH).
// For both, `tl_isolate_chk`: isolated only with nothing in flight on the manager port, its outputs
// zero then, no new message there while a change is pending, otherwise beats passed through. Every
// isolation follows `isolate` within `MaxDrain` cycles.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_isolate;
  import tl_pkg::*;
  import tl_test_pkg::*;

  (* astli_sweep = "0, 1" *)
  parameter bit Terminate = 1'b0;
  (* astli_sweep = "UL, UH" *)
  parameter tl_level_e Level = UH;

  // TL-UH: bursts of up to 4 beats.
  localparam tl_cfg_t Cfg = (Level == UL) ? tl_ul_cfg(.data_width(4), .mst_width(3)) :
                            tl_uh_cfg(.data_width(4), .max_size(4), .mst_width(3));
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TA       = 2ns; // drive delay
  localparam time         TS       = 5ns; // testbench sample delay, before the monitor's
  localparam time         TT       = 8ns; // sample delay
  localparam int unsigned NTxn     = 2000;
  localparam int unsigned MaxDrain = 200; // cycles from `isolate` to `isolated`

  logic clk, rst_n;
  // 10 ns clock; a run that hangs fails after 1000000 cycles.
  chl_tb_clk_rst #(
    .ResetCycles(4),
    .MaxCycles  (1000000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  // ------------------------------------------------------------------------------------------------
  // Masters -> DUTs -> slaves: 0 on tl_sim_mem, 1 on tl_comb_slave
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(Cfg)
  ) bus_mem (
    .clk_i(clk)
  );
  tl_if #(
    .Cfg(Cfg)
  ) bus_comb (
    .clk_i(clk)
  );

  tl_req_t [1:0] up_req, dn_req;
  tl_rsp_t [1:0] up_rsp, dn_rsp, sl_rsp; // `dn_rsp` is `sl_rsp`, or random bits while isolated
  logic [1:0]    isolate, isolated;
  bit [1:0]      done;                   // the master's traffic is done

  `TL_ASSIGN_TO_REQ(up_req[0], bus_mem)
  `TL_ASSIGN_FROM_RESP(bus_mem, up_rsp[0])
  `TL_ASSIGN_TO_REQ(up_req[1], bus_comb)
  `TL_ASSIGN_FROM_RESP(bus_comb, up_rsp[1])

  // A new random response every cycle.
  logic [$bits(tl_rsp_t)-1:0] junk;
  initial forever begin
    @(posedge clk);
    #(TA);
    for (int unsigned b = 0; b < $bits(junk); b++) junk[b] = 1'($urandom);
  end

  for (genvar i = 0; i < 2; i++) begin : gen_dut
    assign dn_rsp[i] = isolated[i] ? tl_rsp_t'(junk) : sl_rsp[i];

    tl_isolate #(
      .Cfg      (Cfg),
      .Terminate(Terminate)
    ) i_dut (
      .clk_i     (clk),
      .rst_ni    (rst_n),
      .slv_req_i (up_req[i]),
      .slv_rsp_o (up_rsp[i]),
      .mst_req_o (dn_req[i]),
      .mst_rsp_i (dn_rsp[i]),
      .isolate_i (isolate[i]),
      .isolated_o(isolated[i])
    );

    tl_isolate_chk #(
      .Cfg      (Cfg),
      .Terminate(Terminate)
    ) i_iso_chk (
      .clk_i     (clk),
      .rst_ni    (rst_n),
      .isolate_i (isolate[i]),
      .isolated_i(isolated[i]),
      .slv_req_i (up_req[i]),
      .slv_rsp_i (up_rsp[i]),
      .mst_req_i (dn_req[i]),
      .mst_rsp_i (dn_rsp[i])
    );

    // Fatal(0) so the test can count violations. The slave's side never sees the random bits.
    tl_assert #(
      .Cfg  (Cfg),
      .Fatal(1'b0)
    ) i_chk_up (
      .clk_i   (clk),
      .rst_ni  (rst_n),
      .tl_req_i(up_req[i]),
      .tl_rsp_i(up_rsp[i])
    );

    tl_assert #(
      .Cfg  (Cfg),
      .Fatal(1'b0)
    ) i_chk_dn (
      .clk_i   (clk),
      .rst_ni  (rst_n),
      .tl_req_i(dn_req[i]),
      .tl_rsp_i(sl_rsp[i])
    );

    // Raise `isolate` after a random time; drop it soon after, or once isolated and a while later.
    // Each change comes `TA` after a clock edge.
    initial begin
      int unsigned wait_cyc;
      isolate[i] = 1'b0;
      wait (rst_n);
      while (!done[i]) begin
        repeat ($urandom_range(1, 60)) @(posedge clk);
        #(TA);
        isolate[i] = 1'b1;
        if ($urandom_range(0, 3) == 0) begin
          repeat ($urandom_range(1, 4)) @(posedge clk);
        end else begin
          wait_cyc = 0;
          while (!isolated[i]) begin
            @(posedge clk);
            wait_cyc++;
            assert (wait_cyc <= MaxDrain)
              else $error("DUT %0d not isolated %0d cycles after isolate", i, MaxDrain);
          end
          repeat ($urandom_range(1, 60)) @(posedge clk);
        end
        #(TA);
        isolate[i] = 1'b0;
      end
    end
  end

  tl_sim_mem #(
    .Cfg           (Cfg),
    .MaxOutstanding(4),
    .OutOfOrder    (1'b1),
    .MaxStall      (4)
  ) i_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .inject_i(1'b0),
    .req_i   (dn_req[0]),
    .rsp_o   (sl_rsp[0])
  );

  tl_comb_slave #(
    .Cfg(Cfg)
  ) i_comb (
    .clk_i (clk),
    .rst_ni(rst_n),
    .req_i (dn_req[1]),
    .rsp_o (sl_rsp[1])
  );

  // ------------------------------------------------------------------------------------------------
  // Agents
  // ------------------------------------------------------------------------------------------------

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  // No two requests in flight overlap, so the scoreboard can predict every read.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                           .AddrSpaceBytes(256), .MaxOutstanding(8), .NoAddrOverlap(1'b1),
                           .MaxDStall(4)) master_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;

  /// A request must be denied exactly if the error slave took it, in the order of the requests.
  class isolate_scoreboard extends tl_scoreboard #(.Cfg(Cfg));
    bit deny_q[$];
    function new(mailbox #(a_beat_t) a_mbx, mailbox #(d_beat_t) d_mbx);
      super.new(a_mbx, d_mbx);
    endfunction
    virtual function bit expect_denied(input a_beat_t a0);
      if (deny_q.size() == 0) begin
        error($sformatf("%s: not seen on the subordinate port", req_str(a0)));
        return 1'b0;
      end
      return deny_q.pop_front();
    endfunction
  endclass

  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;
  master_t            mst_mem, mst_comb;
  monitor_t           mon;
  isolate_scoreboard  sb;

  // Requests taken while isolated, on the memory's DUT. Sampled before the monitor, so the queue is
  // filled before the scoreboard reads it.
  int unsigned n_taken_isolated, up_a_left;
  initial forever begin
    @(posedge clk);
    #(TS);
    if (rst_n && up_req[0].a_valid && up_rsp[0].a_ready) begin
      if (up_a_left == 0) begin
        sb.deny_q.push_back(isolated[0]);
        if (isolated[0]) n_taken_isolated++;
        up_a_left = tl_num_beats(a_opcode_has_data(up_req[0].a.opcode), int'(up_req[0].a.size),
                                 Cfg.DataWidth);
      end
      up_a_left--;
    end
  end

  initial begin
    a_mbx    = new();
    d_mbx    = new();
    mst_mem  = new(bus_mem);
    mst_comb = new(bus_comb);
    mon      = new(bus_mem, a_mbx, d_mbx);
    sb       = new(a_mbx, d_mbx);
    mst_mem.reset(); // idle before reset ends, so no `valid` is X
    mst_comb.reset();
    wait (rst_n);
    @(posedge clk);

    mon.monitor();
    fork
      sb.run();
    join_none
    ;
    fork
      begin
        mst_mem.run(NTxn); // returns after the last response
        done[0] = 1'b1;
      end
      begin
        mst_comb.run(NTxn);
        done[1] = 1'b1;
      end
    join
    wait (isolate == '0);
    repeat (20) @(posedge clk);

    assert ((sb.n_errors == 0) && (sb.n_msgs == NTxn) && (sb.n_pending() == 0))
      else $error("%0d memory ops: %0d messages checked, %0d pending, %0d errors", NTxn, sb.n_msgs,
                  sb.n_pending(), sb.n_errors);
    assert (Terminate ? (n_taken_isolated > 0) : (n_taken_isolated == 0))
      else $error("requests taken while isolated with Terminate %0b: %0d", Terminate,
                  n_taken_isolated);
    assert ((gen_dut[0].i_chk_up.n_violations == 0) &&
            (gen_dut[0].i_chk_dn.n_violations == 0) &&
            (gen_dut[1].i_chk_up.n_violations == 0) &&
            (gen_dut[1].i_chk_dn.n_violations == 0))
      else $error("checkers silent: DUT 0 %0d up, %0d down; DUT 1 %0d up, %0d down",
                  gen_dut[0].i_chk_up.n_violations, gen_dut[0].i_chk_dn.n_violations,
                  gen_dut[1].i_chk_up.n_violations, gen_dut[1].i_chk_dn.n_violations);
    // Coverage: every case reached.
    assert ((gen_dut[0].i_iso_chk.n_isolations > 10) &&
            (gen_dut[0].i_iso_chk.n_aborts > 0) &&
            (gen_dut[0].i_iso_chk.n_drains > 0) &&
            (Terminate ? (gen_dut[0].i_iso_chk.n_denied > 0) : (gen_dut[0].i_iso_chk.n_held > 0)))
      else $error("DUT 0 coverage: %0d isolations, %0d aborts, %0d drains, %0d held, %0d denied",
                  gen_dut[0].i_iso_chk.n_isolations, gen_dut[0].i_iso_chk.n_aborts,
                  gen_dut[0].i_iso_chk.n_drains, gen_dut[0].i_iso_chk.n_held,
                  gen_dut[0].i_iso_chk.n_denied);
    assert ((gen_dut[1].i_iso_chk.n_isolations > 10) &&
            ((Level == UL) || (gen_dut[1].i_iso_chk.n_early > 0)))
      else $error("DUT 1 coverage: %0d isolations, %0d cycles draining an acked burst",
                  gen_dut[1].i_iso_chk.n_isolations, gen_dut[1].i_iso_chk.n_early);

    $finish;
  end
endmodule
