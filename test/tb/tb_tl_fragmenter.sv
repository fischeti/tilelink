// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `tl_fragmenter`, once per swept `MaxSize`, with bursts of up to 32 bytes (8 beats) on a
// 4-byte bus. `MaxSize = 5` is wires.
//   * Memory: a random master (4 in flight) on an out-of-order `tl_sim_mem`, with a scoreboard:
//     data correct, checkers silent on both sides, every message split into the right number of
//     fragments. A 32-byte Get and Put each become `2**(5 - MaxSize)` fragments and one response.
//   * Denials: a random master on a `tl_rand_slave` that denies 20% of responses, out of order,
//     each from a random sink: checkers silent, and a Get with a later fragment denied marks those
//     beats corrupt. Every opcode, so large atomics are denied here while the master stalls D, and
//     also A between beats. A Get's fragments answered from different sinks go back as one burst.
//   * Same-cycle responses: a random master on `tl_comb_slave`, which answers on the first A beat
//     and acks a Put before its last beat: checkers silent. A 32-byte Intent gets one HintAck, and
//     a 32-byte atomic is denied without reaching the slave.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_fragmenter;
  import tl_pkg::*;
  import tl_test_pkg::*;

  (* astli_sweep = "2, 3, 5" *)
  parameter int unsigned MaxSize = 3;

  localparam tl_cfg_t Cfg    = tl_uh_cfg(.data_width(4), .mst_width(2), .max_size(5));
  localparam tl_cfg_t MstCfg = tl_fragmenter_cfg(Cfg, MaxSize);
  `TL_TYPEDEF_ALL(tl, Cfg)
  `TL_TYPEDEF_ALL(mst, MstCfg)

  localparam time         TA    = 2ns;                // drive delay
  localparam time         TT    = 8ns;                // sample delay
  localparam int unsigned NTxn  = 400;                // requests per master
  localparam int unsigned NFrag = 2 ** (5 - MaxSize); // fragments of a 32-byte message

  logic clk, rst_n;
  // 10 ns clock; a run that hangs fails after 1000000 cycles.
  chl_tb_clk_rst #(
    .ResetCycles(4),
    .MaxCycles  (1000000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  /// Fragments a message becomes. An atomic above `MaxSize` is denied and becomes none.
  function automatic int unsigned n_frags(input a_opcode_e op, input int unsigned size);
    if (size <= MaxSize) return 1;
    if (a_opcode_is_atomic(op)) return 0;
    return 1 << (size - MaxSize);
  endfunction

  // ------------------------------------------------------------------------------------------------
  // Links: master -> DUT -> slave, three times
  // ------------------------------------------------------------------------------------------------

  // Index 0: memory, 1: denials, 2: same-cycle responses.
  localparam int unsigned NumPaths = 3;

  tl_req_t [NumPaths-1:0]  up_req;
  tl_rsp_t [NumPaths-1:0]  up_rsp;
  mst_req_t [NumPaths-1:0] dn_req;
  mst_rsp_t [NumPaths-1:0] dn_rsp;
  int unsigned             up_viol[NumPaths], dn_viol[NumPaths];

  // Per link: A messages, D beats, and first beats seen so far.
  int unsigned up_msgs[NumPaths], dn_msgs[NumPaths], exp_dn_msgs[NumPaths], up_d_beats[NumPaths];
  int unsigned up_d_denied[NumPaths]; // D beats to the master that are denied and corrupt

  for (genvar i = 0; i < NumPaths; i++) begin : gen_path
    tl_fragmenter #(
      .Cfg    (Cfg),
      .MaxSize(MaxSize)
    ) i_dut (
      .clk_i    (clk),
      .rst_ni   (rst_n),
      .slv_req_i(up_req[i]),
      .slv_rsp_o(up_rsp[i]),
      .mst_req_o(dn_req[i]),
      .mst_rsp_i(dn_rsp[i])
    );

    // Fatal(0) so the test can count violations.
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
      .Cfg  (MstCfg),
      .Fatal(1'b0)
    ) i_chk_dn (
      .clk_i   (clk),
      .rst_ni  (rst_n),
      .tl_req_i(dn_req[i]),
      .tl_rsp_i(dn_rsp[i])
    );
    assign up_viol[i] = i_chk_up.n_violations;
    assign dn_viol[i] = i_chk_dn.n_violations;

    // Messages on both sides, from their first beats.
    int unsigned up_left, dn_left;
    initial forever @(posedge clk) begin
      if (rst_n) begin
        if (up_req[i].a_valid && up_rsp[i].a_ready) begin
          if (up_left == 0) begin
            up_msgs[i]++;
            exp_dn_msgs[i] += n_frags(up_req[i].a.opcode, int'(up_req[i].a.size));
            up_left = tl_num_beats(a_opcode_has_data(up_req[i].a.opcode), int'(up_req[i].a.size),
                                   Cfg.DataWidth) -
                      1;
          end else begin
            up_left--;
          end
        end
        if (dn_req[i].a_valid && dn_rsp[i].a_ready) begin
          if (dn_left == 0) begin
            dn_msgs[i]++;
            dn_left = tl_num_beats(a_opcode_has_data(dn_req[i].a.opcode), int'(dn_req[i].a.size),
                                   MstCfg.DataWidth) -
                      1;
          end else begin
            dn_left--;
          end
        end
        if (up_rsp[i].d_valid && up_req[i].d_ready) begin
          up_d_beats[i]++;
          if (up_rsp[i].d.denied && up_rsp[i].d.corrupt) up_d_denied[i]++;
        end
      end
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Slaves
  // ------------------------------------------------------------------------------------------------

  tl_sim_mem #(
    .Cfg           (MstCfg),
    .MaxOutstanding(4),
    .OutOfOrder    (1'b1),
    .MaxStall      (4)
  ) i_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .inject_i(1'b0),
    .req_i   (dn_req[0]),
    .rsp_o   (dn_rsp[0])
  );

  tl_if #(
    .Cfg(MstCfg)
  ) slv_bus (
    .clk_i(clk)
  );
  `TL_ASSIGN_FROM_REQ(slv_bus, dn_req[1])
  `TL_ASSIGN_TO_RESP(dn_rsp[1], slv_bus)

  tl_comb_slave #(
    .Cfg(MstCfg)
  ) i_comb (
    .clk_i (clk),
    .rst_ni(rst_n),
    .req_i (dn_req[2]),
    .rsp_o (dn_rsp[2])
  );

  // Denials: a response is denied or has corrupt beats exactly if one of its fragments was denied
  // (the slave sets `corrupt` only with `denied`) or it is an atomic above `MaxSize`, and Gets with
  // only a later fragment denied.
  // Also counted: Gets answered from more than one sink, and large atomics answered before their
  // last A beat.
  // Same-cycle: Put acks taken before the Put's last A beat.
  int unsigned n_partial, n_deny_bad, n_early, n_sinks, n_atomic_early;
  int unsigned r_left, r_corrupt;
  bit          r_deny[2**Cfg.MstWidth];  // a fragment of this source's request was denied
  bit          r_seen[2**Cfg.MstWidth];  // a D beat of this source's request came from the slave
  bit          r_mixed[2**Cfg.MstWidth]; // ... and its beats came from different sinks
  logic [MstCfg.SlvWidth-1:0] r_sink[2**Cfg.MstWidth]; // the sink of its first beat
  int unsigned a1_left;   // A beats left of the denials master's message
  tl_source_t  a1_src;    // ... its source
  bit          a1_atomic; // ... and it is a large atomic
  int unsigned c_left;
  initial forever @(posedge clk) begin
    if (rst_n) begin
      if (dn_rsp[1].d_valid && dn_req[1].d_ready) begin
        automatic tl_source_t s = dn_rsp[1].d.source;
        if (dn_rsp[1].d.denied) r_deny[s] = 1'b1;
        if (r_seen[s] && (dn_rsp[1].d.sink != r_sink[s])) r_mixed[s] = 1'b1;
        if (!r_seen[s]) r_sink[s] = dn_rsp[1].d.sink;
        r_seen[s] = 1'b1;
      end
      // A first, so `a1_left` is the beats left after this cycle's.
      if (up_req[1].a_valid && up_rsp[1].a_ready) begin
        if (a1_left == 0) begin
          a1_left   = tl_num_beats(a_opcode_has_data(up_req[1].a.opcode), int'(up_req[1].a.size),
                                   Cfg.DataWidth);
          a1_src    = up_req[1].a.source;
          a1_atomic = a_opcode_is_atomic(up_req[1].a.opcode) && (int'(up_req[1].a.size) > MaxSize);
          // On the first beat only: the response may end before the last.
          if (a1_atomic) r_deny[a1_src] = 1'b1;
        end
        a1_left--;
      end
      if (up_rsp[1].d_valid && up_req[1].d_ready) begin
        if (r_left == 0) r_left = tl_num_beats(d_opcode_has_data(up_rsp[1].d.opcode),
                                               int'(up_rsp[1].d.size), Cfg.DataWidth);
        if (up_rsp[1].d.corrupt) r_corrupt++;
        r_left--;
        if (r_left == 0) begin
          if ((up_rsp[1].d.denied || (r_corrupt > 0)) != r_deny[up_rsp[1].d.source]) n_deny_bad++;
          if ((up_rsp[1].d.opcode == AccessAckData) &&
              !up_rsp[1].d.denied &&
              (r_corrupt > 0)) n_partial++;
          if ((up_rsp[1].d.opcode == AccessAckData) && r_mixed[up_rsp[1].d.source]) n_sinks++;
          if (a1_atomic && (a1_left > 0) && (up_rsp[1].d.source == a1_src)) n_atomic_early++;
          r_deny[up_rsp[1].d.source]  = 1'b0;
          r_seen[up_rsp[1].d.source]  = 1'b0;
          r_mixed[up_rsp[1].d.source] = 1'b0;
          r_corrupt = 0;
        end
      end
      // A first, so `c_left` is the beats left after this cycle's.
      if (up_req[2].a_valid && up_rsp[2].a_ready) begin
        if (c_left == 0) c_left = tl_num_beats(a_opcode_has_data(up_req[2].a.opcode),
                                               int'(up_req[2].a.size), Cfg.DataWidth);
        c_left--;
      end
      if (up_rsp[2].d_valid &&
          up_req[2].d_ready &&
          (up_rsp[2].d.opcode == AccessAck) &&
          (c_left > 0)) n_early++;
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Agents
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(Cfg)
  ) mem_bus (
    .clk_i(clk)
  );
  tl_if #(
    .Cfg(Cfg)
  ) deny_bus (
    .clk_i(clk)
  );
  tl_if #(
    .Cfg(Cfg)
  ) comb_bus (
    .clk_i(clk)
  );
  `TL_ASSIGN_TO_REQ(up_req[0], mem_bus)
  `TL_ASSIGN_FROM_RESP(mem_bus, up_rsp[0])
  `TL_ASSIGN_TO_REQ(up_req[1], deny_bus)
  `TL_ASSIGN_FROM_RESP(deny_bus, up_rsp[1])
  `TL_ASSIGN_TO_REQ(up_req[2], comb_bus)
  `TL_ASSIGN_FROM_RESP(comb_bus, up_rsp[2])

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  // Bursts up to 8 beats. Memory: no two requests in flight overlap, so the scoreboard can predict
  // every read.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MemOpsOnly(1'b1), .MaxBurstBeats(8),
                           .AddrSpaceBytes(256), .MaxOutstanding(4), .NoAddrOverlap(1'b1),
                           .MaxDStall(2)) mem_mst_t;
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MemOpsOnly(1'b1), .MaxBurstBeats(8),
                           .MaxOutstanding(4), .MaxDStall(2)) mst_t;
  // Every opcode: atomics above `MaxSize` are denied here while the master stalls D, and A
  // between beats, so the response may end before the request does.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MaxBurstBeats(8), .MaxOutstanding(4),
                           .MaxDStall(2), .MaxAStall(3)) deny_mst_t;
  typedef tl_rand_slave #(.Cfg(MstCfg), .TA(TA), .TT(TT), .DeniedPct(20), .MaxOutstanding(4),
                          .OutOfOrder(1'b1), .RandSink(1'b1)) slave_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) scoreboard_t;

  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;
  mem_mst_t           mem_mst;
  deny_mst_t          deny_mst;
  mst_t        comb_mst;
  slave_t      slv;
  monitor_t    mon;
  scoreboard_t sb;

  function automatic int unsigned sum(input int unsigned v[NumPaths]);
    int unsigned s = 0;
    foreach (v[i]) s += v[i];
    return s;
  endfunction

  /// Send one 32-byte request and check the fragments and response beats it took.
  task automatic directed(
    input int unsigned path,
    input a_opcode_e   op,
    input int unsigned exp_frags,
    input int unsigned exp_d_beats
  );
    automatic a_beat_t     b = new;
    automatic int unsigned dn0 = dn_msgs[path];
    automatic int unsigned d0 = up_d_beats[path];
    b.opcode  = op;
    b.size    = tl_size_t'(5); // 32 bytes
    b.source  = '0;
    b.address = 32'h0000_0080;
    b.mask    = '1;
    b.data    = 32'h1234_5678;
    if (path == 0) mem_mst.send_directed(b); // returns after the response
    else comb_mst.send_directed(b);
    repeat (2) @(posedge clk);
    assert ((dn_msgs[path] - dn0 == exp_frags) && (up_d_beats[path] - d0 == exp_d_beats))
      else $error("32-byte %s: %0d fragments (want %0d), %0d D beats (want %0d)", op.name(),
                  dn_msgs[path] - dn0, exp_frags, up_d_beats[path] - d0, exp_d_beats);
  endtask

  initial begin
    a_mbx    = new();
    d_mbx    = new();
    mem_mst  = new(mem_bus);
    deny_mst = new(deny_bus);
    comb_mst = new(comb_bus);
    slv      = new(slv_bus);
    mon      = new(mem_bus, a_mbx, d_mbx);
    sb       = new(a_mbx, d_mbx);
    // Idle all agents before reset ends, so no `valid` is X.
    mem_mst.reset();
    deny_mst.reset();
    comb_mst.reset();
    slv.reset();
    wait (rst_n);
    @(posedge clk);

    mon.monitor();
    fork
      sb.run();
      slv.run();
    join_none
    ;

    fork
      mem_mst.run(NTxn);
      deny_mst.run(NTxn);
      comb_mst.run(NTxn);
    join
    repeat (20) @(posedge clk);

    assert ((sb.n_errors == 0) && (sb.n_msgs == NTxn) && (sb.n_pending() == 0))
      else $error("memory: %0d messages checked, %0d errors", sb.n_msgs, sb.n_errors);
    assert ((sum(up_viol) == 0) && (sum(dn_viol) == 0))
      else $error("checkers: %0d/%0d/%0d up, %0d/%0d/%0d down", up_viol[0], up_viol[1], up_viol[2],
                  dn_viol[0], dn_viol[1], dn_viol[2]);
    for (int unsigned i = 0; i < NumPaths; i++) begin
      assert ((up_msgs[i] == NTxn) && (dn_msgs[i] == exp_dn_msgs[i]))
        else $error("path %0d: %0d messages, %0d fragments (want %0d)", i, up_msgs[i], dn_msgs[i],
                    exp_dn_msgs[i]);
    end
    assert ((MaxSize == 5) || (sum(dn_msgs) > sum(up_msgs)))
      else $error("nothing was split: %0d messages, %0d fragments", sum(up_msgs), sum(dn_msgs));
    assert (n_deny_bad == 0)
      else $error("%0d responses denied or corrupt otherwise than their fragments", n_deny_bad);
    assert ((MaxSize == 5) || (n_partial > 0))
      else $error("no Get with only a later fragment denied");
    assert ((MaxSize == 2) || (n_early > 0)) else $error("no Put acked before its last A beat");
    assert ((MaxSize == 5) || (n_sinks > 0)) else $error("no Get answered from different sinks");
    assert ((MaxSize == 5) || (n_atomic_early > 0))
      else $error("no large atomic answered before its last A beat");

    // One 32-byte message of each kind on a quiet bus.
    mem_mst.max_d_stall = 0;
    directed(0, Get, NFrag, 8);
    directed(0, PutFullData, NFrag, 1);
    directed(2, Intent, NFrag, 1);
    // An atomic larger than `MaxSize` never reaches the slave: 8 denied, corrupt beats come back.
    if (MaxSize < 5) begin
      automatic int unsigned den0 = up_d_denied[2];
      directed(2, ArithmeticData, 0, 8);
      directed(2, LogicalData, 0, 8);
      assert (up_d_denied[2] - den0 == 16)
        else $error("oversized atomics: %0d of 16 D beats denied and corrupt",
                    up_d_denied[2] - den0);
    end
    assert ((sb.n_errors == 0) && (sum(up_viol) == 0) && (sum(dn_viol) == 0))
      else $error("directed: %0d scoreboard errors, %0d/%0d violations", sb.n_errors, sum(up_viol),
                  sum(dn_viol));

    $finish;
  end
endmodule
