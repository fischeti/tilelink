// Testbench-only helpers for this repository's own regression. Deliberately NOT part of the exported
// verification IP (`test/`, Bender target `test`): downstream packages reuse the checker, drivers and
// scoreboard, but bring their own test harness and their own idea of how results should look.
//
// Contents:
//   * `tl_testcase` : per-phase pass/fail bookkeeping; ends the simulation with an exit status a
//                     runner can act on, so no log scraping is needed.

`include "log.svh"

package tl_tb;

  /// Collects the per-phase verdicts of one testbench and ends the simulation with a matching exit
  /// status: `$finish` (0) if every phase passed, `$fatal` (1) otherwise. That keeps the definition
  /// of "did this test pass" inside the testbench — a runner only has to look at the exit code, and
  /// the same testbench behaves identically under any simulator.
  class tl_testcase;
    string       name;
    int unsigned n_checks = 0;
    int unsigned n_failed = 0;

    // Style codes are built into `string` locals and passed as `%s` arguments: a concatenation is
    // not a string literal, so using one as the format makes $display print it as a bit vector.

    function new(input string name);
      this.name = name;
      $display("%s=== %s ===%s", `TL_BOLD, name, `TL_RST);
    endfunction

    /// Record one phase result. `info` is appended to the log line (counts, observed message, ...).
    function void check(input bit ok, input string what, input string info = "");
      string verdict = ok ? {`TL_GREEN, "PASS", `TL_RST} : {`TL_RED, "FAIL", `TL_RST};
      string detail  = (info == "") ? "" : {`TL_DIM, "  ", info, `TL_RST};
      n_checks++;
      if (!ok) n_failed++;
      // Only pad `what` when a detail column follows, so plain lines carry no trailing blanks.
      $display("  %s  %s", verdict, (detail == "") ? what : $sformatf("%-58s%s", what, detail));
    endfunction

    /// Abandon the run immediately (safety timeout, unreachable state, ...) — always a failure.
    function void abort(input string why);
      $display("  %sFAIL%s  %s", `TL_RED, `TL_RST, why);
      $fatal(1, "%s: %s", name, why);
    endfunction

    /// Print the verdict and end the simulation.
    function void finish();
      string style = (n_failed == 0) ? {`TL_BOLD, `TL_GREEN} : {`TL_BOLD, `TL_RED};
      string counts = (n_failed == 0) ? $sformatf("%0d checks", n_checks)
                                      : $sformatf("%0d of %0d checks failed", n_failed, n_checks);
      $display("%s=== %s: %s (%s) ===%s",
               style, name, (n_failed == 0) ? "PASS" : "FAIL", counts, `TL_RST);
      if (n_failed == 0) $finish;
      else               $fatal(1, "%s failed", name);
    endfunction
  endclass

endpackage
