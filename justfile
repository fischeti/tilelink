# Bender targets that make up the local design (no external dependencies).
flist_targets := "-t rtl -t test -t tb"
slang_flist   := ".slang/tilelink.f"

# List available recipes.
default:
    @just --list

# Regenerate the slang-server build file list from Bender (local sources only, --no-deps).
# Run after adding or removing sources in Bender.yml.
slang-flist:
    @bender script flist-plus {{flist_targets}} --no-deps > {{slang_flist}}

# Lint all sources with slang (fast syntax/semantic check, no hierarchy elaboration).
lint-slang: slang-flist
    slang --lint-only -f {{slang_flist}}

# Lint all sources with verilator (elaborates hierarchy, catches synthesis-relevant issues).
# -Wno-MULTITOP: tb/ intentionally holds multiple independent, self-contained top modules.
lint-verilator: slang-flist
    verilator --lint-only -Wno-MULTITOP -F {{slang_flist}}

# Run both linters.
lint: lint-slang lint-verilator
