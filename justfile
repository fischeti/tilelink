# Bender targets making up the design, dependencies included. `test` and `tb` are **scoped to this
# package** (`tilelink:test`), because those names mean something else in a dependency
flist_targets := "-t rtl -t tilelink:test -t tilelink:tb -t tech_cells_generic_exclude_deprecated"

flist := ".slang/tilelink.f"

# Per-testbench Verilator artefacts land in build/<top>/.
build_dir := "build"

# Verilator flags shared by every simulation build.
sim_flags := "--binary --timing --assert -Wno-fatal -j 0 --quiet"

# The testbenches print their own verdict, so the Verilator runtime should print nothing on top:
# tb/verilator_hooks.cpp replaces the default $finish/$stop/$fatal reporting, and +verilator+quiet
# (a runtime flag, below) drops the closing simulation report.
sim_hooks := "--CFLAGS '-DVL_USER_FINISH -DVL_USER_STOP -DVL_USER_FATAL' tb/verilator_hooks.cpp"

# The regression: every self-checking testbench top, run in order.
tbs := "tb_tl_assert tb_tl_driver tb_tl_scoreboard tb_tl_cut"

# List available recipes.
default:
    @just --list

# Regenerate the Bender file list shared by the linters and the simulation builds.
flist:
    @bender script flist-plus {{flist_targets}} > {{flist}}

# Lint this project's sources with slang (fast syntax/semantic check, no hierarchy elaboration).
lint-slang: flist
    slang --lint-only -f {{flist}} --suppress-warnings {{justfile_directory()}}/.bender

# Lint this project's sources with verilator.
lint-verilator: flist
    #!/usr/bin/env bash
    set -uo pipefail
    rc=0
    for tb in {{tbs}}; do
      verilator --lint-only --top-module "$tb" lint/deps.vlt -F {{flist}} || rc=1
    done
    exit $rc

# Run both linters.
lint: lint-slang lint-verilator

# Build one testbench top with Verilator into build/<top>/.
build top: flist
    @mkdir -p {{build_dir}}/{{top}}/obj
    @verilator {{sim_flags}} {{sim_hooks}} -F {{flist}} --top-module {{top}} \
        --Mdir {{build_dir}}/{{top}}/obj -o ../{{top}}

# Build and run one testbench.
sim top *args: (build top)
    @{{build_dir}}/{{top}}/{{top}} +verilator+quiet {{args}}

# Run every testbench; fails if any of them does.
test:
    #!/usr/bin/env bash
    set -uo pipefail
    rc=0
    for tb in {{tbs}}; do
      just sim "$tb" || rc=1
    done
    if [ "$rc" -eq 0 ]; then echo "=== regression: PASS ==="; else echo "=== regression: FAIL ==="; fi
    exit $rc

# Remove all build and simulation artefacts.
clean:
    rm -rf {{build_dir}} {{flist}}
