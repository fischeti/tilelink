// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Test for `tl_err_slv` on a TL-UH and a TL-UL link.
//   * Random traffic (TL-UH: all opcodes, bursts), 4 in flight: no violations, every D beat is
//     denied, and every data beat is corrupt and zero.
//   * One request per kind of message: the A and D beat counts are exact.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_err_slv;
  import tl_pkg::*;
  import tl_test_pkg::*;

  // TL-UL: single beats only. TL-UH: bursts up to 8 beats, exactly `MaxSize`.
  (* astli_sweep = "UL, UH" *)
  parameter tl_level_e Level = UH;

  localparam tl_cfg_t Cfg = (Level == UL) ? tl_ul_cfg(.data_width(4), .mst_width(2)) :
                            tl_uh_cfg(.data_width(4), .mst_width(2), .max_size(5));
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TA   = 2ns; // drive delay
  localparam time         TT   = 8ns; // sample delay
  localparam int unsigned NTxn = 500;

  logic clk, rst_n;
  // 10 ns clock; a run that hangs fails after 500000 cycles.
  chl_tb_clk_rst #(
    .ResetCycles(4),
    .MaxCycles  (500000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  tl_if #(
    .Cfg(Cfg)
  ) bus (
    .clk_i(clk)
  );

  tl_req_t req;
  tl_rsp_t rsp;
  `TL_ASSIGN_TO_REQ(req, bus)
  `TL_ASSIGN_FROM_RESP(bus, rsp)

  tl_err_slv #(
    .Cfg(Cfg)
  ) i_dut (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(req),
    .slv_rsp_o(rsp)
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

  // Accepted beats, and D beats that break the error-slave rules.
  int unsigned a_beats, d_beats, d_data_beats, n_not_denied, n_not_corrupt, n_nonzero;
  initial forever @(posedge clk) begin
    if (rst_n) begin
      if (req.a_valid && rsp.a_ready) a_beats <= a_beats + 1;
      if (rsp.d_valid && req.d_ready) begin
        d_beats <= d_beats + 1;
        if (!rsp.d.denied) n_not_denied <= n_not_denied + 1;
        if (d_opcode_has_data(rsp.d.opcode)) begin
          d_data_beats <= d_data_beats + 1;
          if (!rsp.d.corrupt) n_not_corrupt <= n_not_corrupt + 1;
          if (rsp.d.data != '0) n_nonzero <= n_nonzero + 1;
        end
      end
    end
  end

  // Bursts up to 8 beats (size 5 on a 4-byte bus).
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MaxBurstBeats(8),
                           .MaxOutstanding(4)) master_t;
  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;

  master_t mst;

  /// Send one request and check the beat counts on both channels.
  task automatic directed(
    input a_opcode_e   op,
    input int unsigned size,
    input int unsigned exp_a,
    input int unsigned exp_d
  );
    automatic a_beat_t     b = new;
    automatic int unsigned a0 = a_beats;
    automatic int unsigned d0 = d_beats;
    b.opcode  = op;
    b.size    = tl_size_t'(size);
    b.source  = '0;
    b.address = 32'h0000_0100; // aligned for every size used here
    b.mask    = '1;
    b.data    = 32'hdead_beef;
    mst.send_directed(b); // returns after the response
    repeat (2) @(posedge clk);
    assert ((a_beats - a0 == exp_a) && (d_beats - d0 == exp_d))
      else $error("%s, %0d bytes -> %0d A beat(s), %0d D beat(s): got %0d A, %0d D", op.name(),
                  1 << size, exp_a, exp_d, a_beats - a0, d_beats - d0);
  endtask

  initial begin
    mst = new(bus);
    mst.reset();
    wait (rst_n);
    @(posedge clk);

    // ---- random traffic ----
    mst.run(NTxn); // returns after the last response
    repeat (10) @(posedge clk);
    assert (i_chk.n_violations == 0)
      else $error("%0d random messages, 4 outstanding -> checker silent: %0d violations", NTxn,
                  i_chk.n_violations);
    assert ((d_beats > 0) && (n_not_denied == 0))
      else $error("every D beat is denied: %0d of %0d not denied", n_not_denied, d_beats);
    assert ((d_data_beats > 0) && (n_not_corrupt == 0) && (n_nonzero == 0))
      else $error("every data beat is corrupt and zero: %0d of %0d not corrupt, %0d nonzero",
                  n_not_corrupt, d_data_beats, n_nonzero);

    // ---- beat counts per kind of message ----
    if (Level == UL) begin
      directed(Get, 2, 1, 1);
      directed(PutFullData, 2, 1, 1);
      directed(PutPartialData, 2, 1, 1);
    end else begin
      directed(Get, 2, 1, 1);
      directed(Get, 4, 1, 4);
      directed(PutFullData, 4, 4, 1);
      directed(PutPartialData, 5, 8, 1);
      directed(ArithmeticData, 3, 2, 2);
      directed(LogicalData, 2, 1, 1);
      directed(Intent, 5, 1, 1);
    end
    assert (i_chk.n_violations == 0)
      else $error("directed requests -> checker silent: %0d violations", i_chk.n_violations);

    $finish;
  end
endmodule
