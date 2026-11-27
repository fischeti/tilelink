// Test for `tl_source_remap`, once per swept `NumIds`, on TL-UH and TL-UL links.
//   * Memory: four random masters (4 in flight each) go through `tl_mux`, so the wide source uses
//     its upper bits, then through the remapper onto an out-of-order `tl_sim_mem`. Scoreboards per
//     port check data and that every response comes back on the right port with its source. Up to
//     16 requests compete for `NumIds` IDs: A must stall when all are taken, never exceed them.
//   * Same-cycle responses: a random master behind a second remapper on `tl_comb_slave`, which
//     answers on the first A beat. The response's ID is not in the table yet, and (TL-UH) a Put
//     burst's AccessAck frees its ID before the burst ends.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_source_remap;
  import tl_pkg::*;
  import tl_test_pkg::*;
  import tl_tb_pkg::tl_testcase;

  (* astli_sweep = "1, 3, 8" *)
  parameter int unsigned NumIds = 3;
  // TL-UL links: single beats only.
  (* astli_sweep = "UL, UH" *)
  parameter tl_level_e Level = UH;

  localparam int unsigned NumPorts = 4;
  localparam tl_cfg_t     Cfg      = (Level == UL) ? tl_ul_cfg(.data_width(4), .mst_width(2)) :
                                     tl_uh_cfg(.data_width(4), .size_width(3), .mst_width(2));
  localparam tl_cfg_t     WideCfg  = tl_mux_cfg(Cfg, NumPorts);
  localparam tl_cfg_t     NarCfg   = tl_source_remap_cfg(WideCfg, NumIds);
  `TL_TYPEDEF_ALL(tl, Cfg)
  `TL_TYPEDEF_ALL(wide, WideCfg)
  `TL_TYPEDEF_ALL(nar, NarCfg)

  localparam time         TCLK = 10ns;
  localparam time         TA   = 2ns; // drive delay
  localparam time         TT   = 8ns; // sample delay
  localparam int unsigned NTxn = 300; // requests per master
  localparam int unsigned Win  = 256; // bytes per port

  logic clk, rst_n;
  initial begin
    clk = 1'b0;
    forever #(TCLK / 2) clk = ~clk;
  end

  // ------------------------------------------------------------------------------------------------
  // Memory: masters -> tl_mux -> DUT -> tl_sim_mem
  // ------------------------------------------------------------------------------------------------

  tl_req_t [NumPorts-1:0] up_req;
  tl_rsp_t [NumPorts-1:0] up_rsp;
  // The DUT passes `a.source` to `d.source` and the mux routes `d_ready` by it: split the structs,
  // or Verilator sees a loop.
  wide_req_t mid_req /* verilator split_var */ ;
  wide_rsp_t mid_rsp /* verilator split_var */ ;
  nar_req_t  dn_req;
  nar_rsp_t  dn_rsp;

  tl_mux #(
    .Cfg     (Cfg),
    .NumPorts(NumPorts)
  ) i_mux (
    .clk_i     (clk),
    .rst_ni    (rst_n),
    .slv_reqs_i(up_req),
    .slv_rsps_o(up_rsp),
    .mst_req_o (mid_req),
    .mst_rsp_i (mid_rsp)
  );

  tl_source_remap #(
    .Cfg   (WideCfg),
    .NumIds(NumIds)
  ) i_dut (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(mid_req),
    .slv_rsp_o(mid_rsp),
    .mst_req_o(dn_req),
    .mst_rsp_i(dn_rsp)
  );

  tl_sim_mem #(
    .Cfg           (NarCfg),
    .MaxOutstanding(8),
    .OutOfOrder    (1'b1),
    .MaxStall      (4)
  ) i_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .inject_i(1'b0),
    .req_i   (dn_req),
    .rsp_o   (dn_rsp)
  );

  // Fatal(0) so the test can count violations.
  tl_assert #(
    .Cfg  (WideCfg),
    .Fatal(1'b0)
  ) i_chk_mid (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(mid_req),
    .tl_rsp_i(mid_rsp)
  );

  tl_assert #(
    .Cfg  (NarCfg),
    .Fatal(1'b0)
  ) i_chk_dn (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(dn_req),
    .tl_rsp_i(dn_rsp)
  );

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) scoreboard_t;

  // Results per port, written when the port is done.
  bit          done[NumPorts];
  int unsigned up_viol[NumPorts];
  int unsigned sb_msgs[NumPorts];
  int unsigned sb_errors[NumPorts];
  int unsigned sb_pending[NumPorts];
  int unsigned sb_reord[NumPorts];

  for (genvar i = 0; i < NumPorts; i++) begin : gen_port
    tl_if #(
      .Cfg(Cfg)
    ) bus (
      .clk_i(clk)
    );

    tl_req_t req;
    tl_rsp_t rsp;
    `TL_ASSIGN_TO_REQ(req, bus)
    `TL_ASSIGN_FROM_RESP(bus, rsp)
    assign up_req[i] = req;
    assign rsp       = up_rsp[i];

    tl_assert #(
      .Cfg  (Cfg),
      .Fatal(1'b0)
    ) i_chk (
      .clk_i   (clk),
      .rst_ni  (rst_n),
      .tl_req_i(req),
      .tl_rsp_i(rsp)
    );
    assign up_viol[i] = i_chk.n_violations;

    // No two requests in flight overlap, so the scoreboard can predict every read.
    typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                             .AddrSpaceBytes(Win), .AddrBase(i * Win), .MaxOutstanding(4),
                             .NoAddrOverlap(1'b1), .MaxDStall(2)) master_t;

    mailbox #(a_beat_t) a_mbx;
    mailbox #(d_beat_t) d_mbx;
    master_t            mst;
    monitor_t           mon;
    scoreboard_t        sb;

    initial begin
      a_mbx = new();
      d_mbx = new();
      mst   = new(bus);
      mon   = new(bus, a_mbx, d_mbx);
      sb    = new(a_mbx, d_mbx);
      mst.reset(); // idle before reset ends, so no `valid` is X
      @(posedge rst_n);
      @(posedge clk);

      mon.monitor();
      fork
        sb.run();
      join_none
      ;
      mst.run(NTxn); // returns after the last response
      repeat (20) @(posedge clk);

      sb_msgs[i]    = sb.n_msgs;
      sb_errors[i]  = sb.n_errors;
      sb_pending[i] = sb.n_pending();
      sb_reord[i]   = sb.n_reordered;
      done[i]       = 1'b1;
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Same-cycle responses: master -> DUT -> tl_comb_slave
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(WideCfg)
  ) c_bus (
    .clk_i(clk)
  );

  wide_req_t c_up_req;
  wide_rsp_t c_up_rsp;
  nar_req_t  c_dn_req;
  nar_rsp_t  c_dn_rsp;
  `TL_ASSIGN_TO_REQ(c_up_req, c_bus)
  `TL_ASSIGN_FROM_RESP(c_bus, c_up_rsp)

  tl_source_remap #(
    .Cfg   (WideCfg),
    .NumIds(NumIds)
  ) i_dut_comb (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(c_up_req),
    .slv_rsp_o(c_up_rsp),
    .mst_req_o(c_dn_req),
    .mst_rsp_i(c_dn_rsp)
  );

  tl_comb_slave #(
    .Cfg(NarCfg)
  ) i_comb (
    .clk_i (clk),
    .rst_ni(rst_n),
    .req_i (c_dn_req),
    .rsp_o (c_dn_rsp)
  );

  // Wrong sources show up here: a response without a request, or with the wrong opcode or size.
  tl_assert #(
    .Cfg  (WideCfg),
    .Fatal(1'b0)
  ) i_chk_c_up (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(c_up_req),
    .tl_rsp_i(c_up_rsp)
  );

  tl_assert #(
    .Cfg  (NarCfg),
    .Fatal(1'b0)
  ) i_chk_c_dn (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(c_dn_req),
    .tl_rsp_i(c_dn_rsp)
  );

  typedef tl_rand_master #(.Cfg(WideCfg), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                           .MaxOutstanding(8), .MaxDStall(2)) c_master_t;

  c_master_t c_mst;
  bit        c_done;

  initial begin
    c_mst = new(c_bus);
    c_mst.reset();
    @(posedge rst_n);
    @(posedge clk);
    c_mst.run(NTxn);
    repeat (20) @(posedge clk);
    c_done = 1'b1;
  end

  // ------------------------------------------------------------------------------------------------
  // Counters
  // ------------------------------------------------------------------------------------------------

  // Requests in flight on the narrow side of the memory path, from the first A beat to the last D
  // beat; cycles with all IDs taken and a request waiting; beats on both sides.
  int unsigned in_flight, max_in_flight, n_full_wait;
  int unsigned a_left, d_cnt;
  int unsigned mid_a_beats, mid_d_beats, dn_a_beats, dn_d_beats;
  // Comb path: Put bursts whose AccessAck came on the first beat.
  int unsigned c_early_acks;

  initial forever @(posedge clk) begin
    if (rst_n) begin
      automatic int unsigned f = in_flight;
      if (dn_req.a_valid && dn_rsp.a_ready) begin
        dn_a_beats++;
        if (a_left == 0) begin
          f++;
          a_left = tl_num_beats(a_opcode_has_data(dn_req.a.opcode), int'(dn_req.a.size),
                                Cfg.DataWidth) -
                   1;
        end else begin
          a_left--;
        end
      end
      if (dn_rsp.d_valid && dn_req.d_ready) begin
        dn_d_beats++;
        if (d_cnt + 1 ==
            tl_num_beats(d_opcode_has_data(dn_rsp.d.opcode), int'(dn_rsp.d.size),
                         Cfg.DataWidth)) begin
          f--;
          d_cnt = 0;
        end else begin
          d_cnt++;
        end
      end
      if ((in_flight == NumIds) && mid_req.a_valid && !mid_rsp.a_ready) n_full_wait++;
      in_flight = f;
      if (f > max_in_flight) max_in_flight = f;
      if (mid_req.a_valid && mid_rsp.a_ready) mid_a_beats++;
      if (mid_rsp.d_valid && mid_req.d_ready) mid_d_beats++;

      if (c_dn_req.a_valid &&
          c_dn_rsp.a_ready &&
          c_dn_rsp.d_valid &&
          c_dn_req.d_ready &&
          (c_dn_req.a.opcode inside {PutFullData, PutPartialData}) &&
          (int'(c_dn_req.a.size) > $clog2(Cfg.DataWidth))) c_early_acks++;
    end
  end

  function automatic int unsigned sum(input int unsigned v[NumPorts]);
    int unsigned s = 0;
    foreach (v[i]) s += v[i];
    return s;
  endfunction

  tl_testcase tc;

  initial begin
    tc    = new($sformatf("tb_tl_source_remap[NumIds=%0d,Level=%s]", NumIds, Level.name()));
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;

    foreach (done[i]) wait (done[i]);
    wait (c_done);

    tc.check((sum(sb_errors) == 0) && (sum(sb_msgs) == NumPorts * NTxn) && (sum(sb_pending) == 0),
             $sformatf("%0d ports x %0d random memory ops -> scoreboards clean", NumPorts, NTxn),
             $sformatf("checked %0d/%0d/%0d/%0d messages, %0d errors", sb_msgs[0], sb_msgs[1],
                       sb_msgs[2], sb_msgs[3], sum(sb_errors)));
    tc.check((NumIds == 1) || (sum(sb_reord) > 0), "responses come back out of order",
             $sformatf("%0d reordered", sum(sb_reord)));
    tc.check((sum(up_viol) == 0) && (i_chk_mid.n_violations == 0) && (i_chk_dn.n_violations == 0),
             "memory path: checkers silent",
             $sformatf("%0d up, %0d wide, %0d narrow", sum(up_viol), i_chk_mid.n_violations,
                       i_chk_dn.n_violations));
    tc.check((mid_a_beats == dn_a_beats) && (mid_d_beats == dn_d_beats),
             "beat counts match -> nothing lost or duplicated",
             $sformatf("A %0d/%0d, D %0d/%0d wide/narrow", mid_a_beats, dn_a_beats, mid_d_beats,
                       dn_d_beats));
    tc.check(max_in_flight == NumIds,
             $sformatf("at most %0d requests in flight, and reached", NumIds),
             $sformatf("max %0d", max_in_flight));
    tc.check(n_full_wait > 0, "all IDs taken -> A waits", $sformatf("%0d cycles", n_full_wait));
    tc.check((i_chk_c_up.n_violations == 0) && (i_chk_c_dn.n_violations == 0),
             $sformatf("%0d requests answered in their first cycle -> checkers silent", NTxn),
             $sformatf("%0d wide, %0d narrow", i_chk_c_up.n_violations, i_chk_c_dn.n_violations));
    if (Level == UH) tc.check(c_early_acks > 0, "Put bursts acked before their last A beat",
                              $sformatf("%0d", c_early_acks));

    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #10ms;
    tc.abort("timeout");
  end
endmodule
