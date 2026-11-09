# Testbenches run by `just test`.
tbs := "tb_tl_assert tb_tl_driver tb_tl_scoreboard tb_tl_cut tb_tl_err_slv tb_tl_demux tb_tl_mux tb_tl_xbar tb_tl_to_mem"

# `--top` for every testbench.
tops := "--top " + replace(tbs, " ", " --top ")

# List available recipes.
default:
    @just --list

# Format all sources.
fmt:
    astli fmt

# Check formatting, lint and design.
lint:
    astli fmt --check
    astli lint {{tops}}
    astli check {{tops}}

# Build and run one testbench. Run from the package root: the build args use relative paths.
sim top *args:
    astli run --top {{top}} -- +verilator+quiet {{args}}

# Run all testbenches.
test:
    #!/usr/bin/env bash
    set -uo pipefail
    rc=0
    for tb in {{tbs}}; do
      just sim "$tb" || rc=1
    done
    if [ "$rc" -eq 0 ]; then echo "=== regression: PASS ==="; else echo "=== regression: FAIL ==="; fi
    exit $rc

# Write the file list for slang-server.
flist:
    astli files -q {{tops}} > .slang/tilelink.f

# Remove build output.
clean:
    astli clean
