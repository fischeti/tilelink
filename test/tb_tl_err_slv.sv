// Test for `tl_err_slv`.
//   * Random TL-UH traffic with bursts, 4 in flight: no violations, every D beat is denied, and every
//     data beat is corrupt and zero.
//   * One request per kind of burst: the A and D beat counts are exact.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "log.svh"

(* astli_test *)
module tb_tl_err_slv;
  import tl_pkg::*;
  import tl_test_pkg::*;
  import tl_tb_pkg::tl_testcase;

  localparam tl_cfg_t Cfg = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 2, SlvWidth: 1};
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TCLK = 10ns;
  localparam time         TA   = 2ns; // drive delay
  localparam time         TT   = 8ns; // sample delay
  localparam int unsigned NTxn = 500;

  logic clk, rst_n;
  initial begin
    clk = 1'b0;
    forever #(TCLK / 2) clk = ~clk;
  end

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
    .Cfg     (Cfg),
    .Level   (UH),
    .Fatal   (1'b0),
    .LogStyle(`TL_DIM),
    .LogReset(`TL_RST)
  ) i_chk (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(req),
    .tl_rsp_i(rsp)
  );

  // Accepted beats, and D beats that break the error-slave rules.
  int unsigned a_beats, d_beats, d_data_beats, n_not_denied, n_not_corrupt, n_nonzero;
  always_ff @(posedge clk) begin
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
  typedef tl_rand_master #(.Cfg(Cfg), .Level(UH), .TA(TA), .TT(TT), .MaxBurstBeats(8),
                           .MaxOutstanding(4)) master_t;
  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;

  master_t    mst;
  tl_testcase tc;

  /// Send one request and check the beat counts on both channels.
  task automatic directed(
    input a_opcode_e op,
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
    tc.check((a_beats - a0 == exp_a) && (d_beats - d0 == exp_d),
             $sformatf("%s, %0d bytes -> %0d A beat(s), %0d D beat(s)", op.name(), 1 << size, exp_a,
                       exp_d),
             $sformatf("got %0d A, %0d D", a_beats - a0, d_beats - d0));
  endtask

  initial begin
    tc  = new("tb_tl_err_slv");
    mst = new(bus);
    mst.reset();
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    // ---- random traffic ----
    mst.run(NTxn); // returns after the last response
    repeat (10) @(posedge clk);
    tc.check(i_chk.n_violations == 0,
             $sformatf("%0d random TL-UH messages, 4 outstanding -> checker silent", NTxn),
             $sformatf("%0d violations", i_chk.n_violations));
    tc.check((d_beats > 0) && (n_not_denied == 0), "every D beat is denied",
             $sformatf("%0d of %0d not denied", n_not_denied, d_beats));
    tc.check((d_data_beats > 0) && (n_not_corrupt == 0) && (n_nonzero == 0),
             "every data beat is corrupt and zero",
             $sformatf("%0d of %0d not corrupt, %0d nonzero", n_not_corrupt, d_data_beats,
                       n_nonzero));

    // ---- beat counts per kind of burst ----
    directed(Get, 2, 1, 1);
    directed(Get, 4, 1, 4);
    directed(PutFullData, 4, 4, 1);
    directed(PutPartialData, 5, 8, 1);
    directed(ArithmeticData, 3, 2, 2);
    directed(LogicalData, 2, 1, 1);
    directed(Intent, 5, 1, 1);
    tc.check(i_chk.n_violations == 0, "directed requests -> checker silent",
             $sformatf("%0d violations", i_chk.n_violations));

    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #5ms;
    tc.abort("timeout");
  end
endmodule
