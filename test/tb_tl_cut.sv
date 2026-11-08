// Test for `tl_cut`: runs the checks in `tl_cut_bench` with 0, 1 and 3 cuts, one after the other.
`include "tilelink/typedef.svh"

module tb_tl_cut;
  import tl_pkg::*;
  import tl_tb_pkg::tl_testcase;

  localparam tl_cfg_t Cfg  = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 2, SlvWidth: 1};
  localparam time     TCLK = 10ns;

  logic clk, rst_n;
  initial begin
    clk = 1'b0;
    forever #(TCLK / 2) clk = ~clk;
  end

  tl_cut_bench #(
    .Cfg    (Cfg),
    .NumCuts(0)
  ) i_cut0 (
    .clk_i (clk),
    .rst_ni(rst_n)
  );
  tl_cut_bench #(
    .Cfg    (Cfg),
    .NumCuts(1)
  ) i_cut1 (
    .clk_i (clk),
    .rst_ni(rst_n)
  );
  tl_cut_bench #(
    .Cfg    (Cfg),
    .NumCuts(3)
  ) i_cut3 (
    .clk_i (clk),
    .rst_ni(rst_n)
  );

  tl_testcase tc;

  initial begin
    tc    = new("tb_tl_cut");
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    i_cut0.run(tc);
    i_cut1.run(tc);
    i_cut3.run(tc);
    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #30ms;
    tc.abort("timeout");
  end
endmodule
