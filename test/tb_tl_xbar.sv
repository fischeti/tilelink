// Test for `tl_xbar`: runs the checks in `tl_xbar_bench` with 0 and 1 cuts per link, side by side.
module tb_tl_xbar;
  import tl_tb_pkg::tl_testcase;

  localparam time TCLK = 10ns;

  logic clk, rst_n;
  initial begin
    clk = 1'b0;
    forever #(TCLK / 2) clk = ~clk;
  end

  tl_xbar_bench #(
    .NumCuts(0)
  ) i_cut0 (
    .clk_i (clk),
    .rst_ni(rst_n)
  );
  tl_xbar_bench #(
    .NumCuts(1)
  ) i_cut1 (
    .clk_i (clk),
    .rst_ni(rst_n)
  );

  tl_testcase tc;

  initial begin
    tc    = new("tb_tl_xbar");
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;

    i_cut0.run(tc);
    i_cut1.run(tc);
    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #20ms;
    tc.abort("timeout");
  end
endmodule
