// Helpers for this repo's testbenches. Not exported with the VIP in `dv/`.

package tl_tb_pkg;

  /// Records pass/fail per check and ends the simulation: exit 0 if all passed, 1 otherwise.
  class tl_testcase;
    string       name;
    int unsigned n_checks = 0;
    int unsigned n_failed = 0;

    function new(input string name);
      this.name = name;
      $display("=== %s ===", name);
    endfunction

    /// Record one check. `info` is added to the log line.
    function void check(input bit ok, input string what, input string info = "");
      n_checks++;
      if (!ok) n_failed++;
      // Pad `what` only if `info` follows.
      $display("  %s  %s", ok ? "PASS" : "FAIL",
               (info == "") ? what : $sformatf("%-58s  %s", what, info));
    endfunction

    /// Fail and stop now, e.g. on a timeout.
    function void abort(input string why);
      $display("  FAIL  %s", why);
      $fatal(1, "%s: %s", name, why);
    endfunction

    /// Print the result and end the simulation.
    function void finish();
      string counts = (n_failed == 0) ? $sformatf("%0d checks", n_checks) :
                      $sformatf("%0d of %0d checks failed", n_failed, n_checks);
      $display("=== %s: %s (%s) ===", name, (n_failed == 0) ? "PASS" : "FAIL", counts);
      if (n_failed == 0) $finish;
      else $fatal(1, "%s failed", name);
    endfunction
  endclass

endpackage
