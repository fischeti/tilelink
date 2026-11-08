# Bender targets. `test` and `tb` are scoped to this package, so dependencies' testbenches stay out.
flist_targets := "-t rtl -t tilelink:test -t tilelink:tb -t tech_cells_generic_exclude_deprecated"

flist := ".slang/tilelink.f"

# Build output goes to build/<top>/.
build_dir := "build"

sim_flags := "--binary --timing --assert -Wno-fatal -j 0 --quiet"

# Quieter Verilator output; the testbenches print their own result.
sim_hooks := "--CFLAGS '-DVL_USER_FINISH -DVL_USER_STOP -DVL_USER_FATAL' tb/verilator_hooks.cpp"

# Testbenches run by `just test`.
tbs := "tb_tl_assert tb_tl_driver tb_tl_scoreboard tb_tl_cut"

# List available recipes.
default:
    @just --list

# Generate the file list.
flist:
    @bender script flist-plus {{flist_targets}} > {{flist}}

# Lint with slang.
lint-slang: flist
    slang --lint-only -f {{flist}} --suppress-warnings {{justfile_directory()}}/.bender

# Lint with Verilator, once per testbench top.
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

# Build one testbench.
build top: flist
    @mkdir -p {{build_dir}}/{{top}}/obj
    @verilator {{sim_flags}} {{sim_hooks}} -F {{flist}} --top-module {{top}} \
        --Mdir {{build_dir}}/{{top}}/obj -o ../{{top}}

# Build and run one testbench.
sim top *args: (build top)
    @{{build_dir}}/{{top}}/{{top}} +verilator+quiet {{args}}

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

# Remove build output.
clean:
    rm -rf {{build_dir}} {{flist}}
