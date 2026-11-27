// Test for `tl_xbar`: runs the checks in `tl_xbar_bench`, once per swept `NumCuts` per link, on TL-UH
// and TL-UL links.
(* astli_test *)
module tb_tl_xbar;

  (* astli_sweep = "0, 1" *)
  parameter int unsigned NumCuts = 0;
  // TL-UL links: single beats only.
  (* astli_sweep = "UL, UH" *)
  parameter tl_pkg::tl_level_e Level = tl_pkg::UH;

  logic clk, rst_n;
  // 10 ns clock; a run that hangs fails after 2000000 cycles.
  chl_tb_clk_rst #(
    .ResetCycles(4),
    .MaxCycles  (2000000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  tl_xbar_bench #(
    .NumCuts(NumCuts),
    .Level  (Level)
  ) i_bench (
    .clk_i (clk),
    .rst_ni(rst_n)
  );

  initial begin
    wait (rst_n);

    i_bench.run();
    $finish;
  end
endmodule
