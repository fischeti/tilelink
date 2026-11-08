// ANSI colors for testbench output. Not exported, so the VIP in `test/` must not include it.
// Set the macros to "" for plain logs.

`ifndef TILELINK_TB_LOG_SVH_
`define TILELINK_TB_LOG_SVH_

`define TL_RST   "\033[0m"
`define TL_BOLD  "\033[1m"
`define TL_DIM   "\033[2m"
`define TL_RED   "\033[31m"
`define TL_GREEN "\033[32m"

`endif // TILELINK_TB_LOG_SVH_
