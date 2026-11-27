// Test for `tl_to_mem` in front of `mem_model`, on a TL-UH and a TL-UL link.
//   * Random traffic (TL-UH: all opcodes, bursts), 4 in flight, random grants and latencies, random
//     D backpressure: scoreboard and checker clean, atomics denied, the credit limit and the
//     descriptor FIFO limit are reached.
//   * TL-UH, ideal memory, no backpressure: an 8-beat Get and an 8-beat Put each take one beat per
//     cycle.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_to_mem;
  import tl_pkg::*;
  import tl_test_pkg::*;
  import tl_tb_pkg::tl_testcase;

  // TL-UL: single beats only. TL-UH: bursts up to 8 beats, exactly `MaxSize`.
  (* astli_sweep = "UL, UH" *)
  parameter tl_level_e Level = UH;

  localparam tl_cfg_t Cfg = (Level == UL) ? tl_ul_cfg(.data_width(4), .mst_width(2)) :
                            tl_uh_cfg(.data_width(4), .size_width(3), .mst_width(2), .max_size(5));
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TCLK           = 10ns;
  localparam time         TA             = 2ns; // drive delay
  localparam time         TT             = 8ns; // sample delay
  localparam int unsigned NTxn           = 1000;
  localparam int unsigned MaxOutstanding = 2;   // below the master's 4, so both limits are hit

  logic clk, rst_n;
  initial begin
    clk = 1'b0;
    forever #(TCLK / 2) clk = ~clk;
  end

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

  tl_req_t req;
  tl_rsp_t rsp;
  `TL_ASSIGN_TO_REQ(req, bus)
  `TL_ASSIGN_FROM_RESP(bus, rsp)

  logic     mem_req, mem_gnt, mem_we, mem_rvalid, ideal;
  tl_addr_t mem_addr;
  tl_data_t mem_wdata, mem_rdata;
  tl_mask_t mem_be;

  tl_to_mem #(
    .Cfg           (Cfg),
    .MaxOutstanding(MaxOutstanding)
  ) i_dut (
    .clk_i       (clk),
    .rst_ni      (rst_n),
    .slv_req_i   (req),
    .slv_rsp_o   (rsp),
    .mem_req_o   (mem_req),
    .mem_gnt_i   (mem_gnt),
    .mem_addr_o  (mem_addr),
    .mem_we_o    (mem_we),
    .mem_wdata_o (mem_wdata),
    .mem_be_o    (mem_be),
    .mem_rvalid_i(mem_rvalid),
    .mem_rdata_i (mem_rdata)
  );

  mem_model #(
    .AddrWidth(Cfg.AddrWidth),
    .DataBytes(Cfg.DataWidth)
  ) i_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .ideal_i (ideal),
    .req_i   (mem_req),
    .gnt_o   (mem_gnt),
    .addr_i  (mem_addr),
    .we_i    (mem_we),
    .wdata_i (mem_wdata),
    .be_i    (mem_be),
    .rvalid_o(mem_rvalid),
    .rdata_o (mem_rdata)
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

  int unsigned n_op[8];                    // A messages per opcode
  int unsigned n_rd, n_wr;                 // granted memory reads and writes
  int unsigned n_in_flight, max_in_flight; // granted accesses without `rvalid`
  int unsigned n_at_limit;                 // cycles with all credits used
  int unsigned n_desc_full;                // cycles with the descriptor FIFO full
  int unsigned a_left;
  initial forever @(posedge clk) begin
    if (rst_n) begin
      automatic int unsigned f = n_in_flight;
      if (req.a_valid && rsp.a_ready) begin
        if (a_left == 0) begin
          n_op[req.a.opcode] <= n_op[req.a.opcode] + 1;
          a_left <= tl_num_beats(a_opcode_has_data(req.a.opcode), int'(req.a.size), Cfg.DataWidth) -
                    1;
        end else begin
          a_left <= a_left - 1;
        end
      end
      if (mem_req && mem_gnt) begin
        if (mem_we) n_wr <= n_wr + 1;
        else n_rd <= n_rd + 1;
        f++;
      end
      if (mem_rvalid) f--;
      n_in_flight <= f;
      if (f > max_in_flight) max_in_flight <= f;
      if (i_dut.credit_q == MaxOutstanding) n_at_limit <= n_at_limit + 1;
      if (!i_dut.desc_ready) n_desc_full <= n_desc_full + 1;
    end
  end

  // Throughput probe: first and last handshake on each channel.
  bit          probe;
  int unsigned a_first, a_last, d_first, d_last, n_a_probe, n_d_probe;
  initial forever @(posedge clk) begin
    if (!probe) begin
      n_a_probe <= 0;
      n_d_probe <= 0;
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
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Agents
  // ------------------------------------------------------------------------------------------------

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;

  /// Atomics must be denied.
  class mem_scoreboard extends tl_scoreboard #(.Cfg(Cfg));
    function new(mailbox #(a_beat_t) a_mbx, mailbox #(d_beat_t) d_mbx);
      super.new(a_mbx, d_mbx);
    endfunction
    virtual function bit expect_denied(input a_beat_t a0);
      return (a0.opcode == ArithmeticData) || (a0.opcode == LogicalData);
    endfunction
  endclass

  // All opcodes, bursts up to 8 beats, no overlap in flight, random D backpressure.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MaxBurstBeats(8),
                           .AddrSpaceBytes(256), .MaxOutstanding(4), .NoAddrOverlap(1'b1),
                           .MaxDStall(3)) master_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;

  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;
  master_t            mst;
  monitor_t           mon;
  mem_scoreboard      sb;
  tl_testcase         tc;

  /// Send one 8-beat request on a quiet bus with an ideal memory.
  task automatic burst(input a_opcode_e op);
    automatic a_beat_t b = new;
    b.opcode  = op;
    b.size    = tl_size_t'(5); // 32 bytes: 8 beats
    b.source  = '0;
    b.address = 32'h0000_0040;
    b.mask    = '1;
    b.data    = 32'h1234_5678;
    @(posedge clk); // probe low for a cycle: reset its counters
    probe = 1'b1;
    mst.send_directed(b); // returns after the response
    repeat (2) @(posedge clk);
    probe = 1'b0;
  endtask

  initial begin
    automatic int unsigned n_rd0, n_wr0;

    tc    = new($sformatf("tb_tl_to_mem[Level=%s]", Level.name()));
    a_mbx = new();
    d_mbx = new();
    mst   = new(bus);
    mon   = new(bus, a_mbx, d_mbx);
    sb    = new(a_mbx, d_mbx);
    mst.reset();
    ideal = 1'b0;
    probe = 1'b0;
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    mon.monitor();
    fork
      sb.run();
    join_none
    ;

    // ---- random traffic ----
    mst.run(NTxn); // returns after the last response
    repeat (20) @(posedge clk);

    tc.check((sb.n_errors == 0) &&
             (sb.n_msgs == NTxn) &&
             (sb.n_pending() == 0) &&
             (i_chk.n_violations == 0),
             $sformatf("%0d random messages -> scoreboard + checker clean", NTxn),
             $sformatf("%0d errors, %0d violations", sb.n_errors, i_chk.n_violations));
    tc.check((n_op[Get] > 0) &&
             (n_op[PutFullData] > 0) &&
             (n_op[PutPartialData] > 0) &&
             ((Level == UL) ||
              ((n_op[ArithmeticData] > 0) && (n_op[LogicalData] > 0) && (n_op[Intent] > 0))),
             "every opcode of the level sent",
             $sformatf("Get %0d, PutFull %0d, PutPartial %0d, Arith %0d, Logic %0d, Intent %0d",
                       n_op[Get], n_op[PutFullData], n_op[PutPartialData], n_op[ArithmeticData],
                       n_op[LogicalData], n_op[Intent]));
    tc.check((n_at_limit > 0) && (max_in_flight <= MaxOutstanding) && (n_desc_full > 0),
             $sformatf("credit and descriptor limits of %0d reached, never exceeded",
                       MaxOutstanding),
             $sformatf("%0d/%0d cycles at the limits, %0d in flight at most", n_at_limit,
                       n_desc_full, max_in_flight));

    if (Level == UH) begin
      // ---- throughput: ideal memory, no backpressure ----
      ideal           = 1'b1;
      mst.max_d_stall = 0;
      n_rd0           = n_rd;
      n_wr0           = n_wr;
      burst(Get);
      tc.check((n_d_probe == 8) && (d_last - d_first == 7) && (n_rd - n_rd0 == 8),
               "8-beat Get, ideal memory -> 8 reads, one D beat per cycle",
               $sformatf("%0d D beats in %0d cycles, %0d reads", n_d_probe, d_last - d_first + 1,
                         n_rd - n_rd0));
      burst(PutFullData);
      tc.check((n_a_probe == 8) && (a_last - a_first == 7) && (n_wr - n_wr0 == 8),
               "8-beat Put, ideal memory -> 8 writes, one A beat per cycle",
               $sformatf("%0d A beats in %0d cycles, %0d writes", n_a_probe, a_last - a_first + 1,
                         n_wr - n_wr0));
      tc.check((sb.n_errors == 0) && (i_chk.n_violations == 0),
               "bursts -> scoreboard + checker clean",
               $sformatf("%0d errors, %0d violations", sb.n_errors, i_chk.n_violations));
    end

    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #10ms;
    tc.abort("timeout");
  end
endmodule
