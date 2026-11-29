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
    astli test --workspace {{filter}} {{args}} -- +verilator+quiet

# Remove build output.
clean:
    astli clean

# Synthesize every point onto ASAP7, or those whose name holds `filter`: `just syn xbar`. See
# docs/synthesis.md for the tools it needs.
syn filter="":
    python3 syn/syn.py {{filter}}
