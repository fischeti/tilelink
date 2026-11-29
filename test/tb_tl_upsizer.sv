// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `tl_upsizer` from a 4-byte bus to 8 and 16 bytes (`Ratio` 2 and 4), on TL-UH with
// bursts up to 64 bytes and on TL-UL (one point each).
//   * Memory: a random master (4 in flight) through the upsizer (TL-UH: and a `tl_atomics`) into an
//     out-of-order `tl_sim_mem`, with a scoreboard: data, byte lanes and atomics' old values
//     correct, bursts of atomics included; an atomic larger than the wide bus denied.
//   * Denials: every opcode, 10% of A data beats corrupt, on a `tl_rand_slave` that denies 20% of
//     responses and marks 10% of the other data beats corrupt, out of order: a wide A beat is
//     corrupt exactly if one of its narrow beats is, and a narrow D beat exactly if its wide beat is.
//   * Same-cycle responses: `tl_comb_slave`, which answers on the first A beat and reads its byte
//     lane numbers: each narrow D beat is the slice of the wide beat its address and beat select,
//     also for a response in the cycle of its request.
// On every path: checkers silent on both sides, each message the same on both sides, every beat
// gathered or split into the right number. Directed on `tl_comb_slave`: the largest Put and Get move
// one narrow beat per cycle.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_upsizer;
  import tl_pkg::*;
  import tl_test_pkg::*;

  (* astli_sweep = "2, 4" *)
  parameter int unsigned Ratio = 2;
  (* astli_sweep = "UL, UH" *)
  parameter tl_level_e Level = UH;

  localparam int unsigned DataWidth    = 4;
  localparam int unsigned MstDataWidth = DataWidth * Ratio;
  localparam int unsigned LgBus        = $clog2(DataWidth);
  localparam int unsigned LgMst        = $clog2(MstDataWidth);
  localparam tl_cfg_t Cfg = (Level == UL) ? tl_ul_cfg(.data_width(DataWidth), .mst_width(2)) :
                            tl_uh_cfg(.data_width(DataWidth), .mst_width(2), .max_size(6));
  localparam tl_cfg_t MstCfg = tl_upsizer_cfg(Cfg, MstDataWidth);
  `TL_TYPEDEF_ALL(tl, Cfg)
  `TL_TYPEDEF_ALL(mst, MstCfg)

  localparam time         TA   = 2ns; // drive delay
  localparam time         TT   = 8ns; // sample delay
  localparam int unsigned NTxn = 600; // requests per master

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

  /// Narrow beats per wide beat of a message.
  function automatic int unsigned group(input logic has_data, input int unsigned size);
    if (!has_data || (size <= LgBus)) return 1;
    return 2 ** (((size < LgMst) ? size : LgMst) - LgBus);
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

  // Per path: messages and beats on both sides, and the beats expected on the other side.
  int unsigned up_msgs[NumPaths], dn_msgs[NumPaths];
  int unsigned dn_a_beats[NumPaths], exp_dn_a_beats[NumPaths];
  int unsigned up_d_beats[NumPaths], exp_up_d_beats[NumPaths];
  // Path 2: cycles of the narrow beats, for the directed phase.
  int unsigned up_a_cyc[$], up_d_cyc[$];

  for (genvar i = 0; i < NumPaths; i++) begin : gen_path
    tl_upsizer #(
      .Cfg         (Cfg),
      .MstDataWidth(MstDataWidth)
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

    int unsigned up_a_left, dn_a_left, dn_d_left;
    initial forever @(posedge clk) begin
      if (rst_n) begin
        if (up_req[i].a_valid && up_rsp[i].a_ready) begin
          if (i == 2) up_a_cyc.push_back(cyc);
          if (up_a_left == 0) begin
            automatic logic has_data = a_opcode_has_data(up_req[i].a.opcode);
            up_msgs[i]++;
            exp_dn_a_beats[i] += tl_num_beats(has_data, int'(up_req[i].a.size), MstDataWidth);
            up_a_left = tl_num_beats(has_data, int'(up_req[i].a.size), DataWidth) - 1;
          end else begin
            up_a_left--;
          end
        end
        if (dn_req[i].a_valid && dn_rsp[i].a_ready) begin
          dn_a_beats[i]++;
          if (dn_a_left == 0) begin
            dn_msgs[i]++;
            dn_a_left = tl_num_beats(a_opcode_has_data(dn_req[i].a.opcode), int'(dn_req[i].a.size),
                                     MstDataWidth) -
                        1;
          end else begin
            dn_a_left--;
          end
        end
        if (dn_rsp[i].d_valid && dn_req[i].d_ready) begin
          if (dn_d_left == 0) begin
            automatic logic has_data = d_opcode_has_data(dn_rsp[i].d.opcode);
            exp_up_d_beats[i] += tl_num_beats(has_data, int'(dn_rsp[i].d.size), DataWidth);
            dn_d_left = tl_num_beats(has_data, int'(dn_rsp[i].d.size), MstDataWidth) - 1;
          end else begin
            dn_d_left--;
          end
        end
        if (up_rsp[i].d_valid && up_req[i].d_ready) begin
          up_d_beats[i]++;
          if (i == 2) up_d_cyc.push_back(cyc);
        end
      end
    end
  end

  // Denials: whether each wide A beat should be corrupt, from the narrow beats gathered into it,
  // and each narrow D beat, from its wide beat.
  bit          exp_a_corrupt_q[$], exp_d_corrupt_q[$];
  bit          grp_corrupt;
  int unsigned grp_left, n_a_corrupt, n_d_corrupt, n_corrupt_bad;
  initial forever @(posedge clk) begin
    if (rst_n) begin
      // Narrow first: the last narrow beat of a group and its wide beat share a cycle.
      if (up_req[1].a_valid && up_rsp[1].a_ready) begin
        if (grp_left == 0) grp_left = group(a_opcode_has_data(up_req[1].a.opcode),
                                            int'(up_req[1].a.size));
        grp_corrupt |= up_req[1].a.corrupt;
        grp_left--;
        if (grp_left == 0) begin
          exp_a_corrupt_q.push_back(grp_corrupt);
          grp_corrupt = 1'b0;
        end
      end
      if (dn_req[1].a_valid && dn_rsp[1].a_ready) begin
        if (exp_a_corrupt_q.size() == 0) n_corrupt_bad++;
        else if (exp_a_corrupt_q.pop_front() != dn_req[1].a.corrupt) n_corrupt_bad++;
        if (dn_req[1].a.corrupt) n_a_corrupt++;
      end
      // Wide first: a wide D beat is taken with its first narrow beat.
      if (dn_rsp[1].d_valid && dn_req[1].d_ready) begin
        repeat (group(d_opcode_has_data(dn_rsp[1].d.opcode), int'(dn_rsp[1].d.size))) begin
          exp_d_corrupt_q.push_back(dn_rsp[1].d.corrupt);
        end
      end
      if (up_rsp[1].d_valid && up_req[1].d_ready) begin
        if (exp_d_corrupt_q.size() == 0) n_corrupt_bad++;
        else if (exp_d_corrupt_q.pop_front() != up_rsp[1].d.corrupt) n_corrupt_bad++;
        if (up_rsp[1].d.corrupt && !up_rsp[1].d.denied) n_d_corrupt++;
      end
    end
  end

  // Same-cycle: byte `b` of narrow D beat `k` of a response is byte lane `slice * DataWidth + b` of
  // the wide bus, `slice` counting on from the request address's.
  tl_addr_t    c_addr[2**Cfg.MstWidth];
  int unsigned c_beat, n_lanes_bad, n_same_cycle;
  initial forever @(posedge clk) begin
    if (rst_n) begin
      if (up_req[2].a_valid && up_rsp[2].a_ready) c_addr[up_req[2].a.source] = up_req[2].a.address;
      if (dn_rsp[2].d_valid &&
          dn_req[2].d_ready &&
          d_opcode_has_data(dn_rsp[2].d.opcode) &&
          dn_req[2].a_valid &&
          dn_rsp[2].a_ready &&
          (dn_req[2].a.source == dn_rsp[2].d.source)) n_same_cycle++;
      if (up_rsp[2].d_valid && up_req[2].d_ready) begin
        if (d_opcode_has_data(up_rsp[2].d.opcode)) begin
          automatic int unsigned off = (c_addr[up_rsp[2].d.source] % MstDataWidth) / DataWidth;
          automatic int unsigned slice = (off + c_beat) % Ratio;
          for (int unsigned b = 0; b < DataWidth; b++) begin
            if (up_rsp[2].d.data[8*b +: 8] != 8'(slice * DataWidth + b)) n_lanes_bad++;
          end
          c_beat++;
          if (c_beat == tl_num_beats(1'b1, int'(up_rsp[2].d.size), DataWidth)) c_beat = 0;
        end
      end
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Slaves
  // ------------------------------------------------------------------------------------------------

  mst_req_t mem_req;
  mst_rsp_t mem_rsp;

  if (Level == UH) begin : gen_atomics
    // `tl_sim_mem` denies atomics.
    tl_atomics #(
      .Cfg(MstCfg)
    ) i_atomics (
      .clk_i    (clk),
      .rst_ni   (rst_n),
      .slv_req_i(dn_req[0]),
      .slv_rsp_o(dn_rsp[0]),
      .mst_req_o(mem_req),
      .mst_rsp_i(mem_rsp)
    );
  end else begin : gen_no_atomics
    assign mem_req   = dn_req[0];
    assign dn_rsp[0] = mem_rsp;
  end

  tl_sim_mem #(
    .Cfg           (MstCfg),
    .MaxOutstanding(4),
    .OutOfOrder    (1'b1),
    .MaxStall      (4)
  ) i_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .inject_i(1'b0),
    .req_i   (mem_req),
    .rsp_o   (mem_rsp)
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
  // Every opcode of the level, bursts up to 16 beats. Memory: a small range, so reads and atomics
  // hit earlier writes, and no overlap in flight, so the scoreboard can predict every read.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MaxBurstBeats(16), .AddrSpaceBytes(256),
                           .MaxOutstanding(4), .NoAddrOverlap(1'b1), .MaxDStall(2)) mem_mst_t;
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MaxBurstBeats(16), .CorruptPct(10),
                           .MaxOutstanding(4), .MaxDStall(2)) deny_mst_t;
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MaxBurstBeats(16), .MemOpsOnly(1'b1),
                           .MaxOutstanding(4), .MaxDStall(2)) comb_mst_t;
  typedef tl_rand_slave #(.Cfg(MstCfg), .TA(TA), .TT(TT), .DeniedPct(20), .CorruptPct(10),
                          .MaxOutstanding(4), .OutOfOrder(1'b1)) slave_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) base_sb_t;

  // `tl_atomics` denies an atomic larger than a wide beat.
  class scoreboard_t extends base_sb_t;
    function new(mailbox #(a_beat_t) a_mbx, mailbox #(d_beat_t) d_mbx);
      super.new(a_mbx, d_mbx);
    endfunction
    virtual function bit expect_denied(input a_beat_t a0);
      return a_opcode_is_atomic(a0.opcode) && (int'(a0.size) > LgMst);
    endfunction
  endclass

  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;
  mem_mst_t           mem_mst;
  deny_mst_t          deny_mst;
  comb_mst_t          comb_mst;
  slave_t             slv;
  monitor_t           mon;
  scoreboard_t        sb;
  int unsigned        n_burst_atomics;

  function automatic int unsigned sum(input int unsigned v[NumPaths]);
    int unsigned s = 0;
    foreach (v[i]) s += v[i];
    return s;
  endfunction

  /// Send one request of the largest size to `tl_comb_slave` and check that its narrow beats on
  /// `q` came one per cycle.
  task automatic directed(input a_opcode_e op, ref int unsigned q[$]);
    automatic a_beat_t     b = new;
    automatic int unsigned beats = 2 ** (Cfg.MaxSize - LgBus);
    b.opcode  = op;
    b.size    = tl_size_t'(Cfg.MaxSize);
    b.source  = '0;
    b.address = 32'h0000_0100;
    b.mask    = '1;
    b.data    = {DataWidth{8'ha5}};
    up_a_cyc.delete();
    up_d_cyc.delete();
    comb_mst.send_directed(b); // returns after the response
    repeat (2) @(posedge clk);
    assert ((q.size() == beats) && (q[q.size()-1] - q[0] == beats - 1))
      else $error("%s of %0d bytes: %0d narrow beats in %0d cycles, want %0d in %0d", op.name(),
                  2 ** Cfg.MaxSize, q.size(), q[q.size()-1] - q[0] + 1, beats, beats);
  endtask

  // Atomics that are bursts on the narrow side and reach the memory.
  initial forever @(posedge clk) begin
    if (rst_n &&
        up_req[0].a_valid &&
        up_rsp[0].a_ready &&
        a_opcode_is_atomic(up_req[0].a.opcode) &&
        (int'(up_req[0].a.size) > LgBus) &&
        (int'(up_req[0].a.size) <= LgMst)) n_burst_atomics++;
  end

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
    assert ((Level == UL) || (n_burst_atomics > 0)) else $error("no narrow burst of an atomic");
    for (int unsigned i = 0; i < NumPaths; i++) begin
      assert ((up_msgs[i] == NTxn) && (dn_msgs[i] == NTxn))
        else $error("path %0d: %0d messages on the narrow side, %0d on the wide side", i,
                    up_msgs[i], dn_msgs[i]);
      assert ((dn_a_beats[i] == exp_dn_a_beats[i]) && (up_d_beats[i] == exp_up_d_beats[i]))
        else $error("path %0d: %0d wide A beats (want %0d), %0d narrow D beats (want %0d)", i,
                    dn_a_beats[i], exp_dn_a_beats[i], up_d_beats[i], exp_up_d_beats[i]);
    end
    assert ((n_corrupt_bad == 0) && (n_a_corrupt > 0) && (n_d_corrupt > 0))
      else $error("denials: %0d beats corrupt otherwise than expected, %0d A and %0d D corrupt",
                  n_corrupt_bad, n_a_corrupt, n_d_corrupt);
    assert ((n_lanes_bad == 0) && (n_same_cycle > 0))
      else $error("same-cycle: %0d narrow D bytes from the wrong lane, %0d same-cycle reads",
                  n_lanes_bad, n_same_cycle);

    // The largest Put and Get on a quiet bus.
    comb_mst.max_d_stall = 0;
    directed(PutFullData, up_a_cyc);
    directed(Get, up_d_cyc);

    assert ((sum(up_viol) == 0) && (sum(dn_viol) == 0))
      else $error("checkers: %0d/%0d/%0d narrow side, %0d/%0d/%0d wide side", up_viol[0],
                  up_viol[1], up_viol[2], dn_viol[0], dn_viol[1], dn_viol[2]);

    $finish;
  end
endmodule
