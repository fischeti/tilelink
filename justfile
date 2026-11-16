# List available recipes.
default:
    @just --list

# Format all sources.
fmt:
    astli fmt

# Check formatting, lint and design, every test's points included. `astli check` takes one point
# at a time: with several points of one test, it reports each assignment as driven twice
# (fischeti/astli#491).
lint:
    #!/usr/bin/env bash
    set -euo pipefail
    astli fmt --check
    astli lint --tests
    astli test --list | while read -r point; do astli check -q --top "$point"; done

# Build and run every test point, or those whose name holds `filter`: `just test xbar`. `args` go
# to `astli test`, as in `just test xbar --seeds 8`. One `astli test` per point: checking several
# points of one test together reports each assignment as driven twice, which stops every build
# (fischeti/astli#491).
test filter="" *args:
    #!/usr/bin/env bash
    set -uo pipefail
    rc=0
    while read -r point; do
      astli test --exact "$point" {{args}} -- +verilator+quiet || rc=1
    done < <(astli test -q --list {{filter}})
    exit $rc

# Write the file list for slang-server.
flist:
    astli files -q > .slang/tilelink.f

# Remove build output.
clean:
    astli clean
