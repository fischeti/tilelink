# TileLink Verification Plan

Status: **draft / agreed direction** (2026-07-05). This document captures *how* we verify the
TileLink IP, decided before the RTL modules are written so the infrastructure is ready when needed.

## 1. Scope & conformance levels

TileLink defines three nested conformance levels: **TL-UL** ⊂ **TL-UH** ⊂ **TL-C**. The current
opcode set in [`tl_pkg`](../rtl/tl_pkg.sv) (`Get`, `PutFullData`, `PutPartialData`, `ArithmeticData`,
`LogicalData`, `Intent` on A; `AccessAck`, `AccessAckData`, `HintAck` on D) targets **TL-UL and
TL-UH**. TL-C (cache-coherent B/C/E channels) is out of scope for now.

The verification infrastructure must be **parameterized by conformance level** so a given DUT is
checked against exactly the subset it claims (e.g. TL-UL forbids bursts and restricts `a_size`).

## 2. Guiding principles

- **Struct-first RTL.** Every synthesizable module uses `req_t`/`rsp_t` struct ports (see
  [`typedef.svh`](../include/tilelink/typedef.svh)). Interfaces never appear in synthesizable RTL.
- **Verilator-native DV.** The only simulator available locally is **Verilator 5.050**; there is no
  commercial sim, no `iverilog`, no `yosys`/`sby`. We push Verilator as far as it goes and stay
  inside its supported SV subset. A **testbench-only** interface is acceptable in the DV layer if it
  simplifies the drivers; RTL stays struct-based, bridged with assign macros.
- **Reusable, portable SV drivers.** Native SystemVerilog (no cocotb, no UVM) so the DV components
  are reusable across projects and other simulators. We prefer features that work *everywhere*
  (hand-rolled `$urandom` randomization) over tool-fragile ones (`rand`+constraints, virtual
  interfaces, `std::mailbox`).
- **Assertions before stimulus.** Protocol-compliance checks are the first and highest-value
  deliverable; they pay off the moment the first module exists.
- **Formal deferred.** No formal tools are installed; properties are written formal-ready so a
  SymbiYosys/Jasper layer is cheap to add later.

## 3. The two-axis reframe

"Interfaces vs UVM" is really two independent choices:

- **Axis A — signal representation at the boundary:** struct ports vs SV interface.
- **Axis B — stimulus & checking methodology:** class-based DV vs UVM vs cocotb vs formal.

Interfaces are *not* required for random drivers or even UVM. They are needed for exactly one reason:
a SystemVerilog `class` cannot reference module signals across the class/module boundary without a
`virtual interface` handle. That single dependency is what Axis A and Axis B get entangled by. We
break the entanglement by keeping RTL struct-ported and confining any interface to the testbench.

## 4. Architecture (layered)

```
                         ┌───────────────────────────────────────────┐
   RTL (synthesizable)   │  tl_xbar / tl_adapter / ...  STRUCT PORTS  │
   struct-ported         │        req_t a, valid;  rsp_t d, ...       │
                         └────────────┬─────────────────┬────────────┘
                                      │ bind            │ `TL_ASSIGN_*` (only if a
                    ┌─────────────────▼──────┐   ┌───────▼──────────┐  DV interface is used)
   Layer 0 (FOSS)   │ tl_assert  (struct BFM │   │  DV connection   │  Layer 1
   Verilator-OK     │ bind checker: SVA +    │   │  (struct BFM     │  (Verilator-subset SV)
   protocol SVA     │ in-flight source table)│   │   module OR      │
                    └────────────────────────┘   │   TB-only intf)  │
                                      ▲           └───────┬──────────┘
   Layer 2 (deferred)┌───────────────┘          ┌────────▼────────────────────┐
   formal: reuse the │  SymbiYosys / Jasper      │ tl_test: driver, rand_master│
   same SVA          │  (great for TL-UL)        │ rand_slave, monitor,        │
                     └───────────────────────────┤ scoreboard, tl_sim_mem      │
                                                 └─────────────────────────────┘
```

### Layer 0 — Protocol assertions (`tl_assert`, do first)

A standalone module with **struct ports** containing the SVA, `bind`-ed onto DUTs. Not embedded in an
interface (decouples checking from the interface we dislike; works on any struct-ported DUT and in
formal). Carefully-written concurrent SVA runs in Verilator with `--assert`. Anything Verilator
cannot handle is guarded with `` `ifndef VERILATOR ``.

**Property catalog (TL-UL / TL-UH):**

*Handshake (per channel A and D) — NOTE, this is where TileLink differs from AXI:*
- TileLink does **not** require valid/payload stability for single beats. Per spec 1.9.3 §4.1 a
  sender may deassert `valid` before a handshake and may change the control/data of an *unaccepted*
  beat. So there is **no** AXI-style "hold stable until ready" assertion (an early draft of the
  checker had one — it was wrong and has been removed).
- The only stability rule is that the control signals of a **burst in progress** (first beat
  accepted, last not yet) stay constant until the burst completes — implemented as
  `a_burst_const` / `d_burst_const` on top of per-channel multi-beat tracking.

*A-channel legality:*
- `a_opcode` is legal for the configured level; for **TL-UL**, `a_size <= $clog2(DataWidth)`
  (single beat, no bursts).
- `a_address` aligned to `2**a_size`.
- `a_mask` contiguous and naturally aligned to `a_size`; `PutFullData` mask covers exactly the active
  lanes (full); `PutPartialData` may be any subset within them.
- `a_corrupt` only on data-bearing opcodes (`PutFullData`/`PutPartialData`/`ArithmeticData`/`LogicalData`).
- **Unique in-flight source:** an `a_source` with a response outstanding must not be reused
  (needs a small in-flight table — procedural code in the bind module, Verilator-friendly).

*D-channel & request/response correspondence (uses the in-flight table):*
- `d_opcode` matches the request: `Get`→`AccessAckData`, `Put*`→`AccessAck`,
  `Arithmetic/LogicalData`→`AccessAckData`, `Intent`→`HintAck`.
- `d_size == a_size` and `d_source == a_source` of the matching request.
- No `d_valid` without a matching outstanding request.
- `d_denied` ⇒ for `AccessAckData`, `d_corrupt` must be 1.

*Request/response ordering (spec §4.2 handshaking rules):*
- **Response not before request (`d_resp_not_before_req`).** A response's *first beat* may be
  **valid** no earlier than the first beat of its request — legal only concurrently (same source,
  same cycle) or after the request was accepted (outstanding). Checked at *valid*-level, so it fires
  even when `d_ready` is low, which the handshake-level `resp_has_req` does not see.
- **Same-cycle ready rule** (response may not be accepted while its own request is rejected) is
  already enforced by `resp_has_req`: the concurrent-request term requires `a_ready`.
- **No burst-beat interleaving** — already implied by `a_burst_const`/`d_burst_const` (control fields,
  incl. source, constant through a burst) plus unique-in-flight-source.

*Reset:* `a_valid`/`d_valid` low during and immediately after reset.

The stability/handshake/alignment properties are pure SVA (also formal-ready). The correspondence
properties need the procedural in-flight tracker; keep the two separable.

### Layer 1 — DV package `tl_test` (Verilator-subset SV)

- **Transactions** (`tl_a_beat`, `tl_d_beat`): plain data classes (no `rand`, no signal handles).
- **Randomization:** constrained `randomize()` is usable (Phase 0 confirmed it in 5.050). Prefer it
  for readability, but keep any legality that needs *complex* constraints hand-rolled with
  `$urandom_range` + rejection loops — that subset is portable to every simulator and older Verilator.
- **Pin wiggling:** Phase 0 confirmed **both** idioms run in Verilator 5.050 — a struct-ported
  `tl_driver` **module** (max portability, no interfaces) *and* a TB-only interface + `virtual`-
  interface class driver (max reuse of the AXI idiom). Recommendation: adopt the AXI-style TB-only
  interface + class driver for reuse, keeping RTL struct-based and bridged via `assign.svh`; fall
  back to the module BFM only if a consuming project is stuck on pre-5.x Verilator.
- **Monitor / scoreboard:** classes fed via `std::mailbox` (confirmed working) or plain queues
  (`[$]`) + `event`/`wait` — either is fine in 5.050.
- **Golden model:** `tl_sim_mem` behavioral memory slave + a `tl_scoreboard` that predicts responses.

### Layer 2 — Formal (deferred)

TL-UL is small and stateless enough that bounded model checking would exhaustively prove the Layer-0
pure-SVA subset. Deferred only because no formal tool is installed; the properties are written to be
reused verbatim.

## 5. Verilator 5.050 capability — measured (Phase 0 spike)

The `test/spike/` probes were run against the installed **Verilator 5.050**. Result: it supports the
**full class-based DV idiom**, contradicting the older "Verilator can't do UVM-style DV" assumption.

| Probe | Feature | Result |
|---|---|---|
| 1 | struct-ported BFM module + hierarchical task calls + `logic [Cfg.Field-1:0]` widths | ✅ |
| 2 | hand-rolled `$urandom_range` + rejection loop | ✅ |
| 3 | dynamic queue `[$]` + `event` + `fork/join` | ✅ |
| 4 | concurrent SVA (`$stable`, `\|=>`) — deliberate violation **fired** | ✅ |
| 5 | `class` + `virtual interface` driver | ✅ |
| 6 | constrained `randomize()` (`rand` + `constraint inside/==`) | ✅ (real solver: `verilated_random`) |
| 7 | `std::mailbox` | ✅ |

**Required flags:** `--binary --timing --assert`.

**Caveats:** (a) needs Verilator ≥5.x with `--timing` — older / `--no-timing` flows won't run the
class DV; (b) constrained `randomize()` was only exercised with simple `inside`/equality — complex
constraints (`dist`, `solve..before`, `foreach` implications) are unverified and may need
hand-rolling; (c) covergroups remain unsupported → functional coverage stays a commercial-sim tier
behind `` `ifndef VERILATOR ``; never let the Verilator tier depend on it; (d) `bind`
parameter/type expressions resolve in the **target module's** scope in Verilator — source a bound
checker's `cfg`/types from a package shared with the DUT, not from TB locals (a direct instantiation
works for a self-contained TB); (e) a comment beginning with the word "Verilator" is parsed as a lint
pragma — don't start comments with it.

**Implication:** we are no longer forced off virtual interfaces / constraints for Verilator's sake.
The only remaining reason to stay conservative is portability to *older* Verilator or other vendor
tools. Reproduce with `./tb/spike/run.sh`.

## 6. Verification topics checklist

1. Conformance-level scoping (parameterize checker + random master).
2. Reference model / golden memory (`tl_sim_mem`) + scoreboard.
3. Functional coverage (commercial-sim tier only).
4. Directed corner cases: `denied`, `corrupt`, partial masks, min/max size, unaligned-but-legal,
   source-ID exhaustion, zero-wait vs max-wait ready.
5. Formal property checking (deferred).
6. X-propagation / reset checking.
7. Interop / equivalence (`tl_chan_compare`; round-trip vs the AXI library).
8. CI tiering: Verilator lint + assert + regression every push; heavier random/coverage nightly.
9. Lint: `verible-verilog-lint` + `verilator --lint-only`.

## 7. Proposed repo structure

```
include/tilelink/
  typedef.svh          # exists; struct type-expression + named-typedef macros
  assign.svh           # exists; interface<->struct TL_ASSIGN_*/TL_SET_* macros
rtl/                   # synthesizable RTL only (Bender: always compiled)
  tl_pkg.sv            # exists
  tl_cut.sv            # exists; A/D register slice (two cc_spill_registers)
test/                  # reusable verification IP (Bender target: test)
  tl_intf.sv           # exists; DV interface, TB-only (clk_i + full A/D incl. a_corrupt)
  tl_assert.sv         # exists; Layer 0 bind checker
  tl_test.sv           # exists; DV package (beats, driver, rand master/slave, monitor, scoreboard)
                       #   exported -> self-contained: no tb/ includes, no tb-only packages
  tl_sim_mem.sv        # exists (Phase 3); struct-ported golden memory slave
tb/                    # local testbenches + tb-only helpers (Bender target: tb, NOT exported)
  include/log.svh      # ANSI style macros; private via include_dirs, not export_include_dirs
  tl_tb_pkg.sv         # package tl_tb: tl_testcase (per-phase verdicts + exit status)
  tb_tl_assert.sv      # Phase 1 checker smoke TB
  tb_tl_driver.sv      # Phase 2 DV driver/rand TB
  tb_tl_scoreboard.sv  # Phase 3 monitor+scoreboard vs golden-memory TB (seed sweep)
  tb_tl_cut.sv         # tl_cut TB: stress stack + memory stack + latency phase
  verilator_hooks.cpp  # quiet $finish/$stop/$fatal overrides (build-side only, not in Bender.yml)
  spike/               # Phase 0 throwaway Verilator capability probes (git-ignored)
lint/
  deps.vlt             # exists; keeps verilator's lint reports off the dependency sources
justfile               # build/lint/regression entry point (see below)
build/                 # per-top Verilator artefacts (git-ignored)
formal/                # deferred
```

### Running

```
just test                     # whole regression
just sim tb_tl_scoreboard     # build + run one testbench
just lint                     # slang + verilator
```

**Testbenches are self-checking.** Each one runs all of its phases — positive *and* negative — in a
single simulation, reports them through `tl_tb::tl_testcase`, and ends with `$finish` (exit 0) if
every phase passed or `$fatal` (exit 1) if any failed. A safety timeout is a failure too, never a
silent pass. So the `justfile` only builds and runs; it holds no notion of what each test does or
what "passing" means, and nothing is decided by scraping logs. The same testbench gives the same
verdict under any simulator.

**Output** is styled through `tb/include/log.svh`: verdicts in green/red, headers bold, and secondary
detail — checker/scoreboard messages, per-phase counts — dimmed, since in a self-test those lines are
expected and the verdict is what matters. Blank the macros there for escape-free logs. That header is
testbench-only, so the exported VIP cannot include it: `tl_assert` takes `LogStyle`/`LogReset`
parameters and `tl_scoreboard` has `log_style`/`log_reset` members, all empty by default, and the
testbenches pass the macros in. Downstream logs therefore stay plain. The
Verilator runtime is silenced so only the testbench speaks: `tb/verilator_hooks.cpp` replaces the
default `$finish`/`$stop`/`$fatal` reporting (via `VL_USER_*`, wired up in the `justfile`) and
`+verilator+quiet` drops the closing simulation report. A failing run still prints Verilator's own
one-line `%Fatal` before exiting 1; running a binary directly, without `+verilator+quiet`, restores
the simulation report.

What makes the negative phases possible in one run: `tl_assert` takes a `Fatal` parameter. It
defaults to 1, so a violation raises `$error` and stops the simulation — the right behaviour when
the checker is bound onto a DUT. The self-tests instantiate it with `Fatal = 0`, which only logs the
violation and bumps `n_violations`, letting the testbench drive a deliberate violation, confirm the
checker saw it, reset the bus, and continue. `tl_sim_mem` follows the same idea with its `inject_i`
port, raised for one phase to corrupt a read response.

A single Bender file list (`.slang/tilelink.f`, regenerated by `just flist`) serves the linters and
all simulation builds; the dependency sources sit in it as `-v` library files, and lint reports are
kept off them by path (details under the `tl_cut` notes in §8). Naming a top with `--top-module`
prunes the other testbenches.

## 8. Phasing

- **Phase 0 — Verilator capability spike** (`tb/spike/`). ✅ **DONE** — Verilator 5.050 supports
  the full class-based DV idiom (see §5). Driver architecture: AXI-style TB-only interface + class
  driver, RTL struct-based.
- **Phase 1 — `tl_assert` checker** + Verilator smoke TB. ✅ **DONE** — `test/tl_assert.sv`
  (opcode/size/alignment/mask/corrupt/denied SVA + in-flight-source tracker that allows concurrent
  responses), `tb/tb_tl_assert.sv` (self-checking, `just sim tb_tl_assert`). Protocol helpers (`tl_num_beats`, …) +
  `tl_level_e` added to `tl_pkg`. Corrected against spec §4.1 (no single-beat stability rule).
  **Burst support added:** per-channel multi-beat tracking, `a_burst_const`/`d_burst_const`
  control-constancy, and burst-aware request/response correspondence (Put burst → `AccessAck`; wide
  `Get` → `AccessAckData` burst). **§4.2 ordering added:** valid-level "response not before request"
  (`d_resp_not_before_req`). TB exercises 2- and 4-beat bursts; negative runs cover misalignment, a
  mid-burst control change, source reuse, and a response with no request (`+NEGRESPNOREQ`). Remaining:
  broaden per-property negative tests; functional coverage.
- **Phase 2 — DV layer `tl_test` + `assign.svh` bridge + directed/random TB.** ✅ **DONE** —
  `include/tilelink/assign.svh` (interface↔struct `TL_ASSIGN_{FROM,TO}_{REQ,RESP}` continuous macros +
  procedural `TL_SET_*`, built on shared A/D payload primitives). `test/tl_test.sv` (package `tl_test`):
  plain `tl_a_beat`/`tl_d_beat` data classes (no `rand`, no signal handles); a `tl_driver` class over a
  `virtual TileLink` — one class serves both sides, master `send_a`/`recv_d` and slave `recv_a`/`send_d`
  touching disjoint signals, plus passive `mon_a`/`mon_d`; a `tl_rand_master` generating **legal** random
  A messages via hand-rolled `$urandom_range`; a
  `tl_rand_slave` returning protocol-correct D (echoed opcode/size/source, one `denied` decision per burst
  → `corrupt`) with random ready back-pressure. Both are **multiple-outstanding capable** (see the
  multi-outstanding note below); the initial Phase-2 drop was single-outstanding. `test/tl_intf.sv` gained a `clk_i` port (for the
  virtual-interface driver) and the previously-missing `a_corrupt` signal. `tb/tb_tl_driver.sv` runs 200
  legal random TL-UH messages (measured mix: all six opcodes, ~36% bursts) with the bound `tl_assert`
  silent, then a negative phase driving one misaligned Get to prove the interface→struct→checker path
  still fires (both phases PASS, warning-free build).
  Verilator 5.050 confirmed on the real design: struct-typed class parameters, parameterized `virtual`
  interfaces, `#TA/#TT` intra-assignment timing, and `$urandom_range` in classes all run. Remaining for
  Phase 3: monitor wiring, scoreboard, `tl_sim_mem`, seed-sweep regression.
- **Phase 3 — monitor + scoreboard + `tl_sim_mem`; pseudo-random regression via `$urandom` seed sweep.**
  ✅ **DONE** — `test/tl_sim_mem.sv` (struct-ported byte-addressable golden memory slave: Get /
  PutFullData / PutPartialData byte-accurate incl. bursts, Intent → HintAck; atomics answered `denied`
  as an unsupported RAM capability, documented — their data integrity stays out of scope, protocol-checked
  by `tl_assert`). `test/tl_test.sv` gained a passive `tl_monitor` (streams every accepted A/D beat into
  two `mailbox`es via the driver's `mon_a`/`mon_d`) and a `tl_scoreboard` (its own byte-accurate golden
  memory; reassembles each A message, then checks the D response's opcode/size/source correspondence,
  never-denied, and — for reads — the returned data on the request's active byte lanes). `tl_rand_master`
  gained `MemOpsOnly` (restrict to the three memory opcodes) and `AddrSpaceBytes` (confine addresses to a
  window so Puts and Gets collide → real write-then-read-back, ~450–490 non-zero read-back lanes checked
  per run). `tb/tb_tl_scoreboard.sv` wires a `MemOpsOnly` master into a 256-byte window against
  `tl_sim_mem` — bridged with `TL_ASSIGN_TO_REQ` / `TL_ASSIGN_FROM_RESP` (first exercise of the
  struct→interface `FROM_` direction) — with the monitor+scoreboard observing and a bound `tl_assert`
  silent. The TB sweeps 8 `$urandom` seeds in one run (all PASS, traffic varies per seed) plus a negative
  phase where `inject_i` makes `tl_sim_mem` corrupt one read response and the scoreboard fires (checker
  stays silent — a data error is not a protocol error). The scoreboard assumes in-order single-outstanding
  responses, so `tb/tb_tl_scoreboard.sv` pins the master to `MaxOutstanding(1)`; a source-keyed
  multi-outstanding/out-of-order scoreboard is future work. Remaining: functional coverage; broaden atomics
  to full data-model.
- **Multiple outstanding (drivers) — ✅ DONE.** `tl_rand_master` and `tl_rand_slave` gained the AXI-style
  decoupled request/response idiom. The master takes `MaxOutstanding` (default 1): a `mailbox`-based
  source-ID pool (`0..min(MaxOutstanding, 2**MstWidth)-1`) doubles as the depth cap and the uniqueness
  guarantee — a requester thread `get()`s a free source per message (blocking at the cap), a responder
  thread drains each D message (keyed on the arriving source, so out-of-order tolerant) and `put()`s the
  source back. The slave takes `MaxOutstanding` + `OutOfOrder`: an accept thread queues A messages
  (a_ready back-pressure when the pending queue is full), a respond thread answers them in request order
  or at random. Both threads touch **disjoint interface nets** (master: `a_*`/`a_valid` vs `d_ready`;
  slave: `a_ready` vs `d_*`/`d_valid`), so the shared `virtual TileLink` sees no whole-struct clobber. The
  `tl_assert` in-flight-source tracker (which already allows concurrent/reordered responses) is the check:
  `tb/tb_tl_driver.sv` now runs the 200-message positive phase at `MaxOutstanding(4)` + `OutOfOrder(1)`
  (observed depth reaches the full 4 in flight) with the checker silent, and the misaligned Get still fires it.
- **Phase 4 — CI tiering, interop/`tl_chan_compare`.** Formal + coverage picked up here or later.

### First RTL module: `tl_cut` (2026-08-02)

`rtl/tl_cut.sv` — the A/D register slice, two `cc_spill_register`s pointing in opposite directions.
Chosen as the first synthesizable module because it carries almost no protocol semantics (A and D are
independent streams; the payload is never inspected), so a green regression means the *infrastructure*
is sound rather than that a reference model was debugged alongside the DUT. It also fixes the RTL
conventions everything after it inherits: `parameter tl_pkg::tl_cfg_t cfg` +
`localparam type req_t = `TL_REQ_T(cfg)` ports, `slv_`/`mst_` port naming (spec 1.9.3 says
master/slave; the subordinate port faces the master), and one `assign … = '{…}` per output struct so
each has a single driver — connecting individual struct members to separate instance output ports
would create several drivers on one packed variable.

`tb/tb_tl_cut.sv` verifies transparency from three angles, all in one simulation:
1. **Stress stack** — `tl_rand_master` (4 outstanding) → cut → `tl_rand_slave` (out of order, random
   back-pressure), with a `tl_assert` on *each* side of the DUT. Adds handshake counters on both
   sides: equal A and D beat counts prove nothing is lost or duplicated.
2. **Memory stack** — a second cut driving `tl_sim_mem` *struct to struct* (no interface, no assign
   macros — the first RTL-to-RTL connection in the repo), with monitor + scoreboard on the master
   side checking read-back data end to end through the cut.
3. **Latency phase** — one directed Get on a quiescent bus must reach the manager port at least one
   cycle after the subordinate port accepted it, and its response likewise coming back.

**Mutation-tested**, since a transparent DUT risks a testbench that passes trivially: forcing
`Bypass(1)` on both spill registers fails only the latency phase (phases 1–2 stay green — they
cannot see the difference), and inverting one D data bit produces 189 scoreboard errors while the
protocol checkers stay silent. Both mutations were reverted.

**Build-flow change this forced.** `cc_spill_register` is the first dependency module the design
instantiates, and the flist was generated `--no-deps`. It is now one `bender` call, dependencies
included, still producing the single `.slang/tilelink.f` that serves the linters, the simulation
builds and the language server:

```
bender script flist-plus -t rtl -t tilelink:test -t tilelink:tb \
                         -t tech_cells_generic_exclude_deprecated
```

Two details in those targets are the whole story. **`test` and `tb` are scoped to this package**
(`tilelink:test`, supported by bender ≥ 0.32): unscoped, they also select each *dependency's* own
testbenches — `common_cells`' import a `rand_verif_pkg` that only appears under further targets, and
chasing that with `-t simulation` yields 225 files instead of 186, 20 slang errors and 162 Verilator
warnings from testbenches this project has no business compiling. **`tech_cells_generic_exclude_deprecated`**
drops the deprecated pad models, whose Verilog-1995 gate primitives Verilator cannot parse at all.
No `--only-includes` pass is needed: the call emits its own include dirs and defines.

Everything in the list is a plain source; nothing is marked as a library. What makes that safe is
that **every consumer names its top**: the simulation build through `--top-module`, and
`lint-verilator` by running once per entry of `tbs`. A single top-less `verilator --lint-only` over
this list does *not* work — lint mode takes no `--top-module`, so it elaborates every module it finds
no instantiation for as a top, and `common_cells` holds modules that are illegal standalone
(`cc_clk_mux_glitch_free`'s parameters have no defaults, cascading into a V3LinkDot internal error:
8 errors, measured). Marking the dependencies `-v` (library files) is the one-flag alternative and
was tried first; per-top runs were preferred as the more explicit statement of what is being linted.
The cost is coverage: **a module no testbench instantiates is never verilator-linted**, and slang —
which elaborates everything — is the backstop. Note also that the deprecated-target exclusion in
pass 2 avoids a hard *parse error*, which no warning suppression could have waived.

**Linting stays scoped to this project**, since a warning in common_cells is not ours to fix and
would drown the ones that are: slang takes `--suppress-warnings <repo>/.bender`, Verilator reads
[`lint/deps.vlt`](../lint/deps.vlt) (`lint_off -file "*.bender*"` — no leading `*/`, or the pattern
misses a relative `.bender/...` path). Verified both ways: at `-Wall`, the dependency modules the
design instantiates produce 62 warnings without the waiver and 0 with it, while a deliberate width
mismatch in `rtl/tl_cut.sv` is still reported. Errors are deliberately *not* waived — an unparseable
dependency is a real problem, and `dep_targets` is where such a file gets excluded.

Natural follow-ups: `tl_multicut` (a `genvar` chain of `tl_cut`, with 0 cuts as passthrough — which
is why `tl_cut` deliberately has no `Bypass` parameter of its own), then `tl_err_slv`, the first
module with real TileLink content (`a_to_d_opcode`, `tl_num_beats`, burst beat counting).

## 9. Reference material

- PULP `axi_test.sv` — class-based drivers/monitor/scoreboard idiom (re-architected here off virtual
  interfaces and constraints).
- PULP `axi_chan_compare.sv` — struct-based equivalence checker (template for `tl_chan_compare`).
- OpenTitan `tlul_pkg` / `tlul_assert.sv` — TL-UL SVA and agent, closely matching our opcode set.
- TileLink spec 1.8.x — conformance levels, mask/alignment/opcode-correspondence rules.
