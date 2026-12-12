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
# `filter`, as in `just formal cut`. Needs OSS CAD Suite's `sby` on the path. Work directories, with
# a trace for every failure, and the whole log go to `build/formal/`.
formal filter="":
    #!/usr/bin/env bash
    set -euo pipefail
    mkdir -p build/formal
    # Every harness, `formal/fv_tl_<module>.sv`, is a top.
    astli files -q -p tilelink-formal $(for f in formal/fv_tl_*.sv; do echo --top "$(basename "$f" .sv)"; done) > build/formal/formal.f
    tasks=$(sby --dumptasks formal/tilelink.sby | grep -F -- "{{filter}}") || { echo "no task matches '{{filter}}'"; exit 1; }
    sby -f --prefix build/formal/tilelink formal/tilelink.sby $tasks | tee build/formal/sby.log | grep --line-buffered ' DONE '

# Synthesize every point onto ASAP7, or those whose name holds `filter`: `just syn xbar`. See
# docs/synthesis.md for the tools it needs.
syn filter="":
    python3 syn/syn.py {{filter}}
