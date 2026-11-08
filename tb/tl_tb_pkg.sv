// Helpers for this repo's testbenches. Not exported with the VIP in `test/`.

`include "log.svh"

package tl_tb;

  /// Records pass/fail per check and ends the simulation: exit 0 if all passed, 1 otherwise.
  class tl_testcase;
    string       name;
    int unsigned n_checks = 0;
    int unsigned n_failed = 0;

    // Styles go in as `%s` arguments: a concatenated format string would print as a bit vector.

    function new(input string name);
      this.name = name;
      $display("%s=== %s ===%s", `TL_BOLD, name, `TL_RST);
    endfunction

    /// Record one check. `info` is added to the log line.
    function void check(input bit ok, input string what, input string info = "");
      string verdict = ok ? {`TL_GREEN, "PASS", `TL_RST} : {`TL_RED, "FAIL", `TL_RST};
      string detail  = (info == "") ? "" : {`TL_DIM, "  ", info, `TL_RST};
      n_checks++;
      if (!ok) n_failed++;
      // Pad `what` only if `info` follows.
      $display("  %s  %s", verdict, (detail == "") ? what : $sformatf("%-58s%s", what, detail));
    endfunction

    /// Fail and stop now, e.g. on a timeout.
    function void abort(input string why);
      $display("  %sFAIL%s  %s", `TL_RED, `TL_RST, why);
      $fatal(1, "%s: %s", name, why);
    endfunction

    /// Print the result and end the simulation.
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
