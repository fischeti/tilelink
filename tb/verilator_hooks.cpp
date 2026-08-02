// Quiet replacements for Verilator's default $finish / $stop / $fatal reporting.
//
// The testbenches print their own verdict (see `tl_test::tl_testcase`) and signal it through the
// exit status, so the runtime should add nothing at all on success and exactly one line on failure.
// The defaults instead print "- <file>:<line>: Verilog $finish", a four-line simulation report, and
// a "%Fatal ... / %Error ... $stop / Aborting..." block that reports a deliberate `$fatal` as an
// "Assertion failed" inside tl_test.sv, which is more confusing than helpful.
//
// Verilator looks for VL_USER_FINISH / VL_USER_STOP / VL_USER_FATAL to suppress its own definitions;
// the justfile defines all three and compiles this file in. Behaviour is otherwise identical to the
// defaults in verilated.cpp: the same context flags are set and a fatal still exits non-zero.

#include "verilated.h"

#include <cstdio>
#include <cstdlib>

void vl_finish(const char* /*filename*/, int /*linenum*/, const char* /*hier*/) VL_MT_UNSAFE {
    Verilated::threadContextp()->gotFinish(true);
}

// Reached after a failed assertion or a `$fatal`, both of which have already printed their own
// message, so this only has to terminate with a non-zero status.
void vl_stop(const char* /*filename*/, int /*linenum*/, const char* /*hier*/) VL_MT_UNSAFE {
    // A $stop that follows a $finish is just the tail of an orderly shutdown; stay quiet.
    if (Verilated::threadContextp()->gotFinish()
        && !Verilated::threadContextp()->executingFinal()) {
        return;
    }
    Verilated::threadContextp()->gotError(true);
    Verilated::threadContextp()->gotFinish(true);
    std::fflush(stdout);
    Verilated::runFlushCallbacks();
    Verilated::runExitCallbacks();
    std::exit(1);
}

// Runtime errors raised by the Verilated library itself carry a message nothing else prints, so
// this one does report — on stderr, without the banner.
void vl_fatal(const char* filename, int linenum, const char* /*hier*/, const char* msg) VL_MT_UNSAFE {
    Verilated::threadContextp()->gotError(true);
    Verilated::threadContextp()->gotFinish(true);
    std::fflush(stdout);
    std::fprintf(stderr, "%s:%d: %s\n", filename, linenum, msg);
    Verilated::runFlushCallbacks();
    Verilated::runExitCallbacks();
    std::exit(1);
}
