# TileLink Verification

How the TileLink IP in this repo is verified.

## Scope

TL-UL and TL-UH: opcodes `Get`, `PutFullData`, `PutPartialData`, `ArithmeticData`, `LogicalData`,
`Intent` on A, and `AccessAck`, `AccessAckData`, `HintAck` on D. TL-C (channels B, C, E) is out of
scope. The checker and the random master take the conformance level as a parameter.

## Principles

- **RTL uses struct ports** (`req_t`/`rsp_t` from [`typedef.svh`](../include/tilelink/typedef.svh)).
  Interfaces appear only in testbenches, connected with the macros in
  [`assign.svh`](../include/tilelink/assign.svh).
- **Verilator is the simulator** (5.050). No UVM, no cocotb: the VIP is plain SystemVerilog, so other
  projects and simulators can reuse it.
- **Testbenches decide pass/fail.** Each one exits 0 or 1. The `justfile` only builds and runs.
- **Formal is deferred**, since no formal tool is installed.

## Components

| Layer | File | What it does |
|---|---|---|
| Checker | `test/tl_assert.sv` | Protocol checker with struct ports, for binding onto a DUT |
| DV package | `test/tl_test.sv` | Beat classes, driver, random master and slave, monitor, scoreboard |
| Memory model | `test/tl_sim_mem.sv` | Memory slave for end-to-end data checks |
| TB interface | `test/tl_intf.sv` | `TileLink` interface for the class-based driver |

### Checker rules

Handshake: unlike AXI, a sender may drop `valid` or change a beat before it is accepted (spec §4.1).
The only stability rule is that control fields stay constant during a burst (`a_burst_const`,
`d_burst_const`).

A channel:
- opcode legal for the level; TL-UL allows only single-beat accesses
- address aligned to `2**size`
- mask is exactly the active byte lanes; for `PutPartialData` a subset of them
- `corrupt` only on opcodes that carry data
- a source is not reused while its response is outstanding

D channel:
- opcode and size match the request (`Get`, atomics → `AccessAckData`; `Put*` → `AccessAck`;
  `Intent` → `HintAck`)
- every response has a request; it may not be valid before the request (§4.2)
- `denied` data responses must set `corrupt`
- `corrupt` only on `AccessAckData`

Reset: no `valid` during reset.

Not checked yet: `param` values.

### DV package

- `tl_driver` drives one side of a `virtual TileLink`, or watches it. Outputs change `TA` after the
  clock edge, inputs are sampled at `TT`.
- `tl_rand_master` sends legal random requests. Each takes a free source ID, so `MaxOutstanding`
  requests can be in flight. Responses may come in any order.
- `tl_rand_slave` answers in order or, with `OutOfOrder`, in random order, with random stalls and
  `denied` responses.
- `tl_monitor` sends accepted beats to mailboxes. `tl_scoreboard` keeps its own copy of memory and
  checks every response. It only supports Get/Put with one request in flight.

## Verilator notes

- Flags: `--binary --timing --assert`.
- Works in 5.050: classes with virtual interfaces, struct-typed class parameters, `std::mailbox`,
  `fork`/`join`, concurrent SVA, simple constrained `randomize()`.
- Not supported: covergroups, so there is no functional coverage yet.
- `bind` resolves parameters in the target module's scope. Take a bound checker's `cfg` from a
  package, not from testbench locals. The testbenches instantiate the checker directly.
- A comment that starts with the word "Verilator" is read as a lint pragma.
- A bare `#N` without a timescale is in ps. Give delays a unit (`#500us`).

## Repo layout

```
include/tilelink/  typedef.svh, assign.svh
rtl/               tl_pkg.sv, tl_cut.sv
test/              reusable VIP (Bender target `test`)
tb/                this repo's testbenches (Bender target `tb`, not exported)
  include/log.svh  ANSI colors; the VIP must not include it
  tl_tb_pkg.sv     tl_testcase: records checks, sets the exit code
lint/deps.vlt      hides Verilator warnings from dependencies
```

## Running

```
just test                    # all testbenches
just sim tb_tl_scoreboard    # one testbench
just lint                    # slang + Verilator
```

Each testbench runs all its phases, including the ones that inject errors, in one simulation and
reports them through `tl_tb::tl_testcase`. A timeout is a failure. To let error phases run,
`tl_assert` has `Fatal = 0` (log and count instead of stopping), and `tl_sim_mem` has `inject_i`
(corrupt one read response).

### File list

`just flist` writes `.slang/tilelink.f`, used by the linters, the simulator and the language server:

```
bender script flist-plus -t rtl -t tilelink:test -t tilelink:tb \
                         -t tech_cells_generic_exclude_deprecated
```

- `tilelink:test` / `tilelink:tb` are scoped to this package (Bender ≥ 0.32). Unscoped, they would
  also pull in the dependencies' testbenches.
- `tech_cells_generic_exclude_deprecated` leaves out pad models that Verilator cannot parse.
- `lint-verilator` runs once per testbench top, because some `common_cells` modules cannot be
  elaborated as tops. A module that no testbench instantiates is only linted by slang.
- Dependency warnings are hidden: slang by `--suppress-warnings .bender`, Verilator by `lint/deps.vlt`.

## Testbenches

| Testbench | Checks |
|---|---|
| `tb_tl_assert` | The checker accepts legal traffic and flags each kind of violation |
| `tb_tl_driver` | Random master and slave produce legal traffic with 4 in flight, out of order |
| `tb_tl_scoreboard` | Scoreboard and `tl_sim_mem` agree over 8 seeds and catch a corrupted read |
| `tb_tl_cut` | `tl_cut` loses no beats, keeps data intact, and registers both channels |

`tb_tl_cut` was checked by breaking the DUT: bypassing the spill registers fails the latency check,
and flipping a data bit fails the scoreboard.

## Open items

- Check `param` values in `tl_assert`.
- Functional coverage, e.g. counters in the monitor.
- Scoreboard for several requests in flight, matched by source.
- X checks: run with `--x-assign unique --x-initial unique`.
- CI running `just lint test`.
- Formal checks of the pure SVA rules.
- Next RTL: `tl_multicut`, `tl_err_slv`.

## References

- TileLink spec 1.9.3 (`.references/tilelink_spec_1.9.3.pdf`)
- PULP `axi_test.sv` (driver idiom) and `axi_chan_compare.sv`
- OpenTitan `tlul_assert.sv`
