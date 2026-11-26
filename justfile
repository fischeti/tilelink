# List available recipes.
default:
    @just --list

# Format all sources.
fmt:
    astli fmt

# Check formatting, lint and design, every test's points included.
lint:
    astli fmt --check
    astli lint --tests
    astli check -q --tests

# Build and run every test point, or those whose name holds `filter`: `just test xbar`. `args` go
# to `astli test`, as in `just test xbar --seeds 8`.
test filter="" *args:
    astli test {{filter}} {{args}} -- +verilator+quiet

# Remove build output.
clean:
    astli clean
