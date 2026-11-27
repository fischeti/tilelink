// Test for `tl_cut`: runs the checks in `tl_cut_bench`, once per swept `NumCuts`.
`include "tilelink/typedef.svh"

(* astli_test *)
module tb_tl_cut;
  import tl_pkg::*;

  localparam tl_cfg_t Cfg = tl_uh_cfg(.data_width(4), .size_width(3), .mst_width(2));

  (* astli_sweep = "0, 1, 3" *)
  parameter int unsigned NumCuts = 1;

  logic clk, rst_n;
  // 10 ns clock; a run that hangs fails after 3000000 cycles.
  chl_tb_clk_rst #(
    .ResetCycles(4),
    .MaxCycles  (3000000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  tl_cut_bench #(
    .Cfg    (Cfg),
    .NumCuts(NumCuts)
  ) i_bench (
    .clk_i (clk),
    .rst_ni(rst_n)
  );

  initial begin
    wait (rst_n);
    @(posedge clk);

    i_bench.run();
    $finish;
  end
endmodule
