# Copyright 2026 Tim Fischer
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

# List available recipes.
default:
    @just --list

# Format all sources.
fmt:
    astli fmt

# Check formatting, lint and design of the workspace, every test's and synthesis point included, and
# tilelink with its features.
lint:
    astli fmt --check --workspace
    astli lint --tests --workspace --all-features
    astli check -q --tests --workspace --all-features

# Build and run every test point, or those whose name holds `filter`: `just test xbar`. `args` go
# to `astli test`, as in `just test xbar --seeds 8`.
test filter="" *args:
    astli test --workspace {{filter}} {{args}}

# Remove build output.
clean:
    astli clean

# Prove the harnesses in `formal/`: every task of `formal/tilelink.sby`, or those whose names hold
# `filter`, as in `just formal cut`. Needs OSS CAD Suite's `sby` on the path or in `SBY`. Work
# directories, with a trace for every failure, go to `build/formal/`.
formal filter="":
    #!/usr/bin/env bash
    set -uo pipefail
    out=build/formal
    sby="${SBY:-sby}"
    mkdir -p "$out"
    if ! command -v "$sby" > /dev/null; then
      echo "error: no sby at '$sby'; put OSS CAD Suite's bin/ on the path or set SBY" >&2
      exit 1
    fi
    # Every harness, `formal/fv_tl_<name>.sv`, is a top.
    tops=$(for f in formal/fv_tl_*.sv; do basename "$f" .sv; done | sed 's/^/--top /')
    astli files -q -p tilelink-formal $tops > "$out/formal.f" || exit 1
    tasks=$(sed -n '/^\[tasks\]/,/^\[/{/^[a-z]/s/ .*//p;}' formal/tilelink.sby | grep -F -- "{{filter}}")
    if [ -z "$tasks" ]; then echo "no task matches '{{filter}}'"; exit 1; fi
    for task in $tasks; do rm -rf "$out/tilelink_$task"; done
    "$sby" -f -j "$(sysctl -n hw.ncpu 2> /dev/null || nproc)" --prefix "$out/tilelink" formal/tilelink.sby $tasks > "$out/sby.log" 2>&1
    rc=0
    for task in $tasks; do
      dir="$out/tilelink_$task"
      if [ ! -f "$dir/status" ]; then echo "ERROR  $task (not run, see $out/sby.log)"; rc=1; continue; fi
      status=$(cut -d' ' -f1 "$dir/status")
      if [ "$status" = PASS ]; then echo "ok    $task"; else echo "$status  $task (see $dir/logfile.txt)"; rc=1; fi
    done
    if [ "$rc" -eq 0 ]; then echo "=== formal: PASS ==="; else echo "=== formal: FAIL ==="; fi
    exit $rc

# Synthesize every point onto ASAP7, or those whose name holds `filter`: `just syn xbar`. See
# docs/synthesis.md for the tools it needs.
syn filter="":
    python3 syn/syn.py {{filter}}
