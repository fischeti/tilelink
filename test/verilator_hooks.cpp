// Quieter replacements for Verilator's $finish / $stop / $fatal handlers. The testbenches print
// their own result, so these print nothing extra and only set the exit code. Enabled by the
// VL_USER_* defines in the justfile.

#include "verilated.h"

#include <cstdio>
#include <cstdlib>

void vl_finish(const char* /*filename*/, int /*linenum*/, const char* /*hier*/) VL_MT_UNSAFE {
    Verilated::threadContextp()->gotFinish(true);
}

// Called after a failed assertion or `$fatal`, which already printed a message.
void vl_stop(const char* /*filename*/, int /*linenum*/, const char* /*hier*/) VL_MT_UNSAFE {
    // A $stop after $finish is part of a normal shutdown.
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

// Errors from the Verilator runtime itself: print the message, since nothing else does.
void vl_fatal(const char* filename, int linenum, const char* /*hier*/, const char* msg) VL_MT_UNSAFE {
    Verilated::threadContextp()->gotError(true);
    Verilated::threadContextp()->gotFinish(true);
    std::fflush(stdout);
    std::fprintf(stderr, "%s:%d: %s\n", filename, linenum, msg);
    Verilated::runFlushCallbacks();
    Verilated::runExitCallbacks();
    std::exit(1);
}
