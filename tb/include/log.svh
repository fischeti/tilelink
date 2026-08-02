// ANSI styling for testbench output. Testbench-only.
//
// This header lives under `tb/include`, which Bender exposes via `include_dirs` rather than
// `export_include_dirs`, so it reaches this repo's testbenches and nothing downstream. The reusable
// VIP in `test/` therefore must not include it: `tl_assert` and `tl_scoreboard` take their style
// strings as parameters, defaulting to empty so downstream logs stay plain.
//
// Change or blank the macros here to restyle every testbench at once — defining them as `""` yields
// plain, escape-free logs.
//
//   `TL_GREEN / `TL_RED   verdicts (PASS / FAIL)
//   `TL_DIM               secondary detail: violation messages, per-phase counts
//   `TL_BOLD              the per-testbench header and final summary
//   `TL_RST               return to the terminal default; every styled span must end with it

`ifndef TILELINK_TB_LOG_SVH_
`define TILELINK_TB_LOG_SVH_

`define TL_RST   "\033[0m"
`define TL_BOLD  "\033[1m"
`define TL_DIM   "\033[2m"
`define TL_RED   "\033[31m"
`define TL_GREEN "\033[32m"

`endif
