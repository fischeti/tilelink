// Test for `tl_cut`: runs the checks in `tl_cut_bench`, once per swept `NumCuts`.
`include "tilelink/typedef.svh"

(* astli_test *)
module tb_tl_cut;
  import tl_pkg::*;
  import tl_tb_pkg::tl_testcase;

  localparam tl_cfg_t Cfg  = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 2, SlvWidth: 1};
  localparam time     TCLK = 10ns;

  (* astli_sweep = "0, 1, 3" *)
  parameter int unsigned NumCuts = 1;

  logic clk, rst_n;
  initial begin
    clk = 1'b0;
    forever #(TCLK / 2) clk = ~clk;
  end

  tl_cut_bench #(
    .Cfg    (Cfg),
    .NumCuts(NumCuts)
  ) i_bench (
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

    i_bench.run(tc);
    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #30ms;
    tc.abort("timeout");
  end
endmodule
