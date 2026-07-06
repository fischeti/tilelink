# Bender targets that make up the local design (no external dependencies).
flist_targets := "-t rtl -t test -t tb"
slang_flist   := ".slang/tilelink.f"

# List available recipes.
default:
    @just --list

# Regenerate the slang-server build file list from Bender (local sources only, --no-deps).
# Run after adding or removing sources in Bender.yml.
slang-flist:
    @bender script flist-plus {{flist_targets}} --no-deps >> {{slang_flist}}
