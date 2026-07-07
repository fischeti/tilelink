# Bender targets that make up the local design (no external dependencies).
flist_targets := "-t rtl -t test -t tb"
slang_flist   := ".slang/tilelink.f"

# List available recipes.
default:
    @just --list

# Regenerate the slang-server build file list from Bender. We lint local sources only (--no-deps),
# but still need the dependency include dirs so headers like common_cells/registers.svh resolve; so
# we first emit every include dir (deps included, via --only-includes), then append the local-only
# defines and file list. Run after adding or removing sources in Bender.yml.
slang-flist:
    @bender script flist-plus {{flist_targets}} --only-includes > {{slang_flist}}
    @bender script flist-plus {{flist_targets}} --no-deps >> {{slang_flist}}

# Lint all sources with slang (fast syntax/semantic check, no hierarchy elaboration).
lint-slang: slang-flist
    slang --lint-only -f {{slang_flist}}

# Lint all sources with verilator (elaborates hierarchy, catches synthesis-relevant issues).
# -Wno-MULTITOP: tb/ intentionally holds multiple independent, self-contained top modules.
lint-verilator: slang-flist
    verilator --lint-only -Wno-MULTITOP -F {{slang_flist}}

# Run both linters.
lint: lint-slang lint-verilator
