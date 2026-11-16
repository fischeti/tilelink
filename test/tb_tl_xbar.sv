// Test for `tl_xbar`: runs the checks in `tl_xbar_bench`, once per swept `NumCuts` per link.
(* astli_test *)
module tb_tl_xbar;
  import tl_tb_pkg::tl_testcase;

  localparam time TCLK = 10ns;

  (* astli_sweep = "0, 1" *)
  parameter int unsigned NumCuts = 0;

  logic clk, rst_n;
  initial begin
    clk = 1'b0;
    forever #(TCLK / 2) clk = ~clk;
  end

  tl_xbar_bench #(
    .NumCuts(NumCuts)
  ) i_bench (
    .clk_i (clk),
    .rst_ni(rst_n)
  );

  tl_testcase tc;

  initial begin
    tc    = new("tb_tl_xbar");
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;

    i_bench.run(tc);
    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #20ms;
    tc.abort("timeout");
  end
endmodule
