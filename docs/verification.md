# TileLink Verification

How the TileLink IP in this repo is verified.

## Scope

TL-UL and TL-UH: opcodes `Get`, `PutFullData`, `PutPartialData`, `ArithmeticData`, `LogicalData`,
`Intent` on A, and `AccessAck`, `AccessAckData`, `HintAck` on D. TL-C (channels B, C, E) is out of
scope. The checker and the random master take the largest message, atomics, the largest atomic and
hints from `Cfg.MaxSize`, `Cfg.Atomics`, `Cfg.AtomicSize` and `Cfg.Hints`.

## Principles

- **RTL uses struct ports** (`req_t`/`rsp_t` from [`typedef.svh`](../include/tilelink/typedef.svh)).
  Interfaces appear only in testbenches, connected with the macros in
  [`assign.svh`](../include/tilelink/assign.svh).
- **astli** manages the package, its dependencies and the builds (`astli.toml`).
- **Verilator is the simulator** (≥ 5.050). No UVM, no cocotb: the VIP is plain SystemVerilog, so
  other projects and simulators can reuse it.
- **Testbenches decide pass/fail.** Each check is an immediate `assert ... else $error(...)`, so the
  first failing one stops the run with exit 1; `$finish` ends a passing run. `astli test` only builds
  and runs.
- **Formal proofs** cover small configurations with SymbiYosys, yosys-slang and PDR, against the
  same `tl_assert` (`just formal`, see [Formal](#formal)).

## Components

| Layer | File | What it does |
|---|---|---|
| Checker | `checks/tl_assert.sv` | Protocol checker with struct ports, for binding onto a DUT; in a proof, it assumes one side's rules |
| Bound checkers | `checks/bind/<module>_bind.sv` | Bind `tl_assert` onto every port of `tl_cut`, `tl_err_slv`, `tl_to_mem`, `tl_demux`, `tl_mux`, `tl_source_remap`, `tl_fifo`, `tl_cdc`, `tl_isolate`, `tl_fragmenter`, `tl_atomics`, `tl_hint_term`, `tl_uh_to_ul`, `tl_downsizer`, `tl_upsizer`, `tl_width_conv` and the TileLink ports of `tl_to_axi` and `tl_from_axi` (array ports through `checks/tl_assert_ports.sv`) |
| DV package | `vip/tl_test_pkg.sv` | Beat classes, driver, random master and slave, monitor, scoreboard |
| Memory model | `vip/tl_sim_mem.sv` | Memory slave for end-to-end data checks; several requests, optionally out of order |
| TB interface | `vip/tl_if.sv` | `tl_if` interface for the class-based driver |
| Same-cycle slave | `vip/tl_comb_slave.sv` | Answers in the cycle of the first A beat; a Put burst gets its AccessAck before its last beat. Byte lane `l` reads `l` |

`checks/` is the `checks` feature and `vip/` the `vip` feature; both are simulation only. The
`assert` feature is `tl_assert` and `tl_assert_ports` without the binds. A downstream package takes
the checkers alone, e.g. for a system simulation, or both to write TileLink testbenches:

```toml
tilelink = { git = "...", features = ["checks"] }
tilelink = { git = "...", features = ["checks", "vip"] }
```

`vip` does not need `checks`, so a simulation can use the agents without the bound checkers.

The bind files check every link inside the RTL, e.g. the 18 links between demuxes, cuts and muxes
in a 3x3 `tl_xbar`. There is one file per module, so astli includes only the binds for modules in
the design. Bound checkers keep `Fatal = 1`: a violation stops the simulation with the instance
path and exit code 1. The testbenches still instantiate their own checkers at the DUT ports, with
`Fatal = 0`, to count violations and run negative phases.

On `tl_isolate`, the manager port's checker sees no responses while isolated, since the module
ignores them then.

### Checker rules

Handshake: unlike AXI, a sender may drop `valid` or change a beat before it is accepted (spec §4.1).
The only stability rule is that control fields stay constant during a burst (`a_burst_const`,
`d_burst_const`).

Every rule is a boolean expression checked at each rising edge, which Verilator and yosys-slang both
take. The rules of the A channel and the sources are the master's, those of the D channel the
slave's. `AssumeMst` and `AssumeSlv` turn one side's rules into assumptions for a proof.

A channel:
- opcode legal, atomics and `Intent` only on a link with `Cfg.Atomics` and `Cfg.Hints`; size at
  most `Cfg.MaxSize`, an atomic's at most `Cfg.AtomicSize`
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

Config: a `Cfg` that `tl_cfg_valid` rejects stops elaboration.

Not checked yet: `param` values.

### DV package

- `tl_driver` drives one side of a `virtual tl_if`, or watches it. Outputs change `TA` after the
  clock edge, inputs are sampled at `TT`.
- `tl_rand_master` sends legal random requests for the link's `Cfg`, at most `MaxBurstBeats` and
  `Cfg.MaxSize`, atomics at most `Cfg.AtomicSize`, with random atomic and hint parameters and data
  on every byte lane. With
  `NoAddrOverlap` and no room left in its window, it waits a cycle per try. Each takes a
  free source ID, so `MaxOutstanding`
  requests can be in flight. Responses may come in any order. With `NoAddrOverlap`, no two
  requests in flight touch the same bytes. `AddrBase` and `AddrSpaceBytes` set its address window,
  which a subclass can spread over several regions by overriding `map_addr()`. `MaxDStall` holds
  `d_ready` low for random cycles, `MaxAStall` `a_valid` between the beats of a burst.
- `tl_rand_slave` answers in order or, with `OutOfOrder`, in random order, with random stalls,
  `denied` responses and, with `CorruptPct`, single corrupt data beats. With `RandSink`, each
  response comes from a random sink.
- `tl_monitor` sends accepted beats to mailboxes. `tl_scoreboard` keeps its own copy of memory and
  checks every response, matched to its request by source. It supports every TL-UH opcode;
  atomics of up to 128 bytes, bursts included, return the data from before their write. A subclass
  can override `expect_denied()`, e.g. to expect denied responses for unmapped addresses.
- `tl_sim_mem` holds up to `MaxOutstanding` requests and, with `OutOfOrder`, answers them in random
  order after up to `MaxStall` cycles.

Requests from different sources are not ordered, so a read that overlaps a write in flight may
return either value. The scoreboard applies writes when the request is accepted, so memory tests
use `NoAddrOverlap`. Without it, the scoreboard fails as soon as a cut sits in front of the memory.

## Formal

`just formal [filter]` proves the harnesses in `formal/` with SymbiYosys (OSS CAD Suite: `sby`,
yosys with yosys-slang, `abc pdr`, rIC3). Each task of `formal/tilelink.sby` is one harness and
configuration; `seq` and `ric3` tasks prove every assertion in every reachable state with PDR or
rIC3, `bmc` tasks check a configuration too large for both for a bounded number of cycles, and `cov`
tasks reach every cover point with bitwuzla. Tasks tagged `slow` take minutes each: `just formal`
and CI leave them out, `just formal-all` and the `formal.yml` workflow, started by hand, run them
too. Work directories, with a trace for each failure, go to `build/formal/`.

A harness `formal/fv_tl_<module>.sv` drives the DUT's ports from free inputs. A `tl_assert` on the
subordinate port assumes the master's rules and checks the DUT's responses; one on the manager port
assumes the slave's rules and checks the DUT's requests. The links are those of `tl_fv_pkg::fv_cfg`:
a 2-byte bus, 6-bit addresses and 4 sources unless `DataWidth` and `MstWidth` say otherwise, and
TL-UH with atomics, hints and bursts up to 4 beats (`uh`) or TL-UL (`ul`). The modules so far only
move data, so a narrow bus loses nothing; it halves the proof time against a 4-byte one.
`tl_fv_in_order` checks a channel that passes beats in order: it follows the beat whose number,
modulo more than the channel holds, is a free input that stays fixed, so the proof covers every
beat. It also checks that the channel takes and offers beats when it should, since the other
properties hold for a channel that never moves.

yosys-slang reads boolean concurrent assertions, assumptions and covers, immediate assertions in
`always_ff` and `always_comb`, and hierarchical references; not `|->`, `|=>` or sequences, and not
`initial` loops. The formal member takes tilelink with `assert`, not `checks`: yosys-slang cannot
elaborate the binds.

| Harness | Proves |
|---|---|
| `fv_tl_atomics` | 4- and 8-byte buses with an ALU of a bus word, and an 8-byte bus with a 4-byte ALU, 2 sources, atomics up to two beats: protocol on both ports, none on the manager port. Each atomic is followed from the subordinate port: the Put of a one-beat atomic keeps its address, size and mask and carries, in its bytes, the result of a reference ALU at the operand's own width, with sign extension for MIN and MAX; the master gets the Get's data as the old value. A denied or corrupt Get gets no Put and passes its `denied` and `corrupt` on; a larger atomic comes back denied and corrupt. Covers: every operation's Put, MIN and MINU disagreeing, an add carrying out of its bytes, a denied Get, a large atomic |
| `fv_tl_cut` | 0 and 1 stages on TL-UH, 1 on TL-UL, and 2 on TL-UH for 12 cycles: protocol on both ports; on each channel beats unchanged and in order, at most two per stage in flight; one stage ready exactly while it holds fewer than two and valid exactly while it holds any, a chain ready while empty and valid while full. Covers: each channel full, a burst on each |
| `fv_tl_fifo` | Depths 0/0, 1/2, 3/1 on TL-UH and 2/2 on TL-UL: protocol on both ports; on each channel beats unchanged and in order, at most the depth in flight; ready exactly while there is room and valid exactly while a beat is held, valid and ready passed through at depth 0. Covers: each channel full, a burst on each |
| `fv_tl_downsizer` | 4 to 2 and 4 to 1 bytes (`Ratio` 2 and 4) and 8 to 2 on TL-UH with wide bursts up to 4 beats, 4 to 2 on TL-UL, and 4 to 4 as wires: protocol on both ports, the narrow one's with `MstCfg`. A: each wide beat goes out as its narrow beats in order, one per active slice from its address's byte offset, with the same control fields and `corrupt`, the slice's mask and data, and the master's beat taken with the first. D: only the last narrow beat of each wide beat goes on, with their control fields, corrupt if any was, and each narrow beat's data in the bytes the request's address and size make active. Covers: a wide Put and Get burst, a message smaller than the narrow bus at a nonzero slice, a wide beat corrupt by an earlier narrow beat |
| `fv_tl_upsizer` | 2 to 4 and 1 to 4 bytes (`Ratio` 2 and 4) and 2 to 8 on TL-UH with narrow bursts up to 4 beats, 2 to 4 on TL-UL, and 2 to 2 as wires: protocol on both ports, the wide one's with `MstCfg`. A: the wide beat goes out with the last of its narrow beats, with their control fields, corrupt if any was, and each narrow beat's data and mask in its slice from the address's byte offset, with no mask bit outside them; a message without data has its natural mask on the wide bus. D: each wide beat goes out as its narrow beats in order, one per active slice from the byte offset of the request's address, with the wide beat's fields and the slave's beat taken with the first. Covers: a narrow Put and Get burst, a message smaller than the narrow bus at a nonzero slice, a wide beat corrupt by an earlier narrow beat |
| `fv_tl_to_mem` | `MaxOutstanding` 2 on a 1-byte TL-UH and TL-UL link, in three parts, each assuming the first: protocol on its port and on the link behind its `tl_atomics`, and memory requests held until granted, aligned, at most `MaxOutstanding` waiting for a response; reads at the word of their Get beat, with their data in that D beat; writes at the word of their Put beat, with its data and mask, and a Put acked only once all its writes are answered. On TL-UH, reads and writes are checked for 12 cycles. Covers: a Get and a Put burst, an Intent, an atomic, every credit in use |
| `fv_tl_xbar` | 2x2 on TL-UH and TL-UL, 1x2, 2x1 and 3x3 on TL-UH, with three address regions and an unmapped one, and free default ports held after reset: protocol on every port, the manager ports' with `MstCfg`. An A beat is taken on a manager port only with its subordinate port's, unchanged but for the port index in its source, and only on the port its address or the default maps it to; one that maps to a port is taken there. A D beat taken on a manager port is taken in the same cycle on the port in its source, unchanged but for it; any other is denied. Covers: each subordinate port reaching each manager port, an unmapped request denied and one sent to the default port, two ports competing for one manager port |
| `fv_tl_cdc` | Depths 2 and 4 on TL-UH, 3 sync stages, and TL-UL, with two free clocks (`multiclock on`), so every ratio and phase, and one reset for both domains. Proved without protocol checkers: on each channel beats leave unchanged and in order, none that did not come in, valid only with one to send, at most `Depth` held. Checked for 24 (TL-UH) and 32 (TL-UL) steps of the global clock, with `tl_assert` in each domain: protocol on both ports. Covers: each channel full, a burst on each |
| `fv_tl_burst_lock` | 2- and 1-byte buses on TL-UH, and TL-UL, one lock on each channel of a link that keeps to the protocol, with free selects: busy exactly while the checker counts a burst in progress, holding the select of the burst's first beat; without bursts never busy, the select passed through. Covers: a burst on each channel held while the select changes |
| `fv_tl_downsizer`, `fv_tl_upsizer` with `Conv` | `tl_width_conv` in the DUT's place, with `tl_width_conv_cfg` on the manager port: 4 to 2 and 4 to 1 bytes on TL-UH and 4 to 2 on TL-UL through the downsizer harness; 2 to 4 on TL-UH and TL-UL and 2 to 2 through the upsizer harness. The same checks as for the bare modules |
| `fv_tl_err_slv` | TL-UH and TL-UL: protocol on its port; every D beat denied with zero data; `d_valid` high exactly while a request is fully in and not yet answered, and `a_ready` exactly while not answering. Covers: a denied data burst, a Put burst answered, requests back to back |
| `fv_tl_demux` | 2 and 3 ports on TL-UH, 3 on TL-UL: protocol on every port, with any select below `NumPorts` on a first A beat. A beats go to the port of the select, held from a burst's first beat, and take its `a_ready`; a D beat is taken from a port exactly when the subordinate port takes it, unchanged, from one port at a time; D is offered exactly while a port offers it, during a D burst only from its port. Covers: a select changed mid-burst, every port offering D, a D burst held while another port waits |
| `fv_tl_mux` | 1, 2 and 3 ports on TL-UH, 3 on TL-UL, 2 sources per port: protocol on every port, the manager port's with `MstCfg`. An A beat is taken on the manager port exactly when on one subordinate port, unchanged but for the port index in the upper source bits; A is offered exactly while a port offers it, during an A burst only from its port. Each D beat goes to the port in its upper source bits, with them removed, and takes that port's `d_ready`. Covers: every port offering A, an A burst held while another port waits, a response to each port |
| `fv_tl_fragmenter` | Fragments of 1 and 2 beats (`MaxSize` 1 and 2) of messages up to 4 beats, and as wires: protocol on both ports, the manager port's with `MstCfg`. Messages up to `MaxSize` pass through. A larger one waits until the manager port is idle and then has it to itself: fragment `k` is its opcode, param and source at `MaxSize` and `address + k * 2**MaxSize`, sent once fragment `k - 1` is answered, with a Put's beats the master's. A Get's fragments' data goes on as one response, denied as its first fragment, corrupt where a fragment is denied or corrupt; a Put's or Intent's acks merge into the last one, denied if any was; the response ends once every fragment is answered. A large atomic never reaches the slave and comes back denied and corrupt. Covers: a 4-fragment Get, Put and Intent, a Put acked before its last beat, a corrupt beat in a Get that is not denied, a Put denied by an earlier fragment, a large atomic, a message waiting for earlier requests |
| `fv_tl_hint_term` | TL-UH, and TL-UL as wires: protocol on both ports, none on the manager port with hints. Other A beats pass through; an Intent is taken exactly while no HintAck waits. The HintAck, with the Intent's size and source, goes out once the slave's D is not inside a burst and holds the slave's D meanwhile; otherwise D passes through. Covers: a HintAck taken, a HintAck waiting for a D burst, an Intent waiting for a HintAck, a request passing while a HintAck waits |
| `fv_tl_isolate` | With and without `Terminate`, on TL-UH and TL-UL: protocol on both ports, the manager port's responses unchecked while isolated, where the slave may drive anything. Isolated in reset and right after it; `isolated_o` changes only to the `isolate_i` of the cycle before, only with nothing in flight on the subordinate port, and always then. While isolated: nothing in flight on the manager port and its outputs zero; without `Terminate` nothing taken or sent, with it every request taken, answered as soon as it is in, and denied. While a change is pending no new message starts; otherwise both ports are the same wires. Covers: an isolation and its end, an `isolate_i` dropped before it, a wait for messages in flight, a burst acked before its last beat while waiting, a request held or denied while isolated |
| `fv_tl_source_remap` | 1, 3 and 4 IDs on TL-UH, 3 on TL-UL, 4 wide sources: protocol on both ports, with the narrow `MstCfg` on the manager port; only IDs below `NumIds`. Every D beat goes back to the source whose request took its ID, by the harness's own table from the manager port's first A beats, and a response on a free ID to the A beat on offer. Other fields, valid and ready pass through; A passes exactly while an ID is free or a burst goes on. Covers: every ID taken while A waits, a response in the cycle of its request, a burst acked before its last beat, an ID taken again |

These were checked by breaking the DUT. `fv_tl_cut`: taking D beats whatever the master's `d_ready`,
or passing A's beat or valid around the stage, each fails; a flipped D data bit fails only
`tl_fv_in_order`, since the protocol rules do not see data. Feeding the second stage's A beats from
the port fails the bounded check of two stages, and an A channel that never takes a beat fails only
the progress check. `fv_tl_fifo`: a D FIFO that ignores `d_ready`, or an A FIFO that flushes, each
fails. `fv_tl_err_slv`: clearing `denied` or `corrupt`, one D beat too few, one A beat too many, or
`a_ready` always high each fails. `fv_tl_isolate`: each breakage `tb_tl_isolate` lists fails. Not
sending requests to the error slave (`Terminate`) fails only the check that it answers, since the
module then hangs without doing anything wrong. `fv_tl_source_remap`: each breakage
`tb_tl_source_remap` lists fails. `fv_tl_demux` and `fv_tl_mux`: each breakage `tb_tl_demux` and
`tb_tl_mux` list fails. `fv_tl_atomics`: MIN and MAX compared unsigned, MINU and MAXU signed, the
sign bit at the bottom of the operand, the old value not masked to the operand's bytes, MAX as MIN,
a swap that keeps the old value, the ALU slice always the lowest, a Put after a corrupt Get, the
operand returned as the old value, and a large atomic not denied. `fv_tl_fragmenter`: each breakage
`tb_tl_fragmenter` lists fails, and so do a Get's later fragments passing their own `sink`, and a
large atomic's response going on past its last beat. `fv_tl_hint_term`: a HintAck inside a D burst,
an Intent sent to the slave or taken while a HintAck waits, the HintAck's source or size not echoed,
the slave's D not held during the HintAck, and the HintAck never or too early cleared.
`fv_tl_downsizer`: each breakage `tb_tl_downsizer` lists fails, and loading the A register on every
slice likewise only at `Ratio = 4`. `fv_tl_upsizer`: each breakage `tb_tl_upsizer` lists fails.
`fv_tl_to_mem`: each breakage `tb_tl_to_mem` lists fails, as do a Put acked before its writes are
answered, full byte enables, and read data taken from the memory before the response FIFO. The
credit limit and the descriptor FIFO's full check fail only on TL-UH: on TL-UL each guards the
other. `fv_tl_xbar`: each breakage `tb_tl_xbar` lists fails, as do ignoring the rule's port and
using the default port without its enable. `fv_tl_cdc`: each breakage `tb_tl_cdc` lists fails,
clocking each of the four FIFO sides from the wrong domain. `fv_tl_burst_lock`: taking the select on
every beat, a burst one beat too long, ignoring whether the message has data, busy from the next
state, or counting without a handshake each fails. `tl_width_conv`: passing the narrow width to its
upsizer fails the proof; branching on the wrong side, or the downsizer's config for an upsizer,
fails elaboration. The upsizer's config for a downsizer is the same config.

## Verilator notes

- Flags: `--binary --timing --assert`.
- Works in 5.050: classes with virtual interfaces, struct-typed class parameters, `std::mailbox`,
  `fork`/`join`, concurrent SVA, simple constrained `randomize()`.
- Not supported: covergroups, so there is no functional coverage yet.
- `bind` resolves parameters in the target module's scope. The bind file uses this: each bound
  checker takes `Cfg` (or `MstCfg`) from its instance. Testbench locals are not visible there.
- A comment that starts with the word "Verilator" is read as a lint pragma.
- The default timescale is `1ns/1ps` (`astli.toml`), since `chl_tb_clk_rst` declares its own. Give
  delays a unit anyway (`#500us`).
- `+verilator+error+limit+N` lets a run continue past `$error`, but it then exits 0. Keep the
  default, which stops at the first error.
- `int` variables are 2-state and start at 0, so they need no initial value.

## Repo layout

```
astli.toml         package, `assert`, `checks` and `vip` features, build profiles; the workspace root
include/tilelink/  typedef.svh, assign.svh, assertions.svh, axi_typedef.svh
rtl/               tl_pkg.sv, tl_axi_pkg.sv, tl_cut.sv, tl_err_slv.sv, tl_demux.sv, tl_mux.sv, tl_xbar.sv,
                   tl_to_mem.sv, tl_source_remap.sv, tl_fifo.sv, tl_cdc.sv, tl_isolate.sv, tl_fragmenter.sv,
                   tl_atomics.sv, tl_hint_term.sv, tl_uh_to_ul.sv, tl_downsizer.sv, tl_upsizer.sv, tl_width_conv.sv,
                   tl_to_axi.sv, tl_from_axi.sv,
                   tl_burst_lock.sv (burst tracking for the demux and mux)
checks/            protocol checkers and binds (features `assert` and `checks`)
vip/               reusable testbench pieces (feature `vip`)
test/              the workspace member `tilelink-test`, not exported
  tb/              the testbenches, tb_tl_<module>.sv and tb_example_soc.sv
  lib/             pieces of single testbenches:
    tl_bfm.sv        simple master for tb_tl_assert
    tl_burst_slave.sv  simple slave for tb_tl_assert, one request at a time
    tl_atomics_order_chk.sv  order of tl_atomics' messages at the slave, for tb_tl_atomics
    tl_isolate_chk.sv  rules of tl_isolate at its ports, for tb_tl_isolate
    mem_model.sv     SRAM-style memory with random grants and latencies, for tb_tl_to_mem
    axi_mem_model.sv  AXI4 memory with atomics, stalls, reordering, interleaved R beats and an error window, which
                     checks the master's side of AXI, for tb_tl_to_axi
    axi_rand_master.sv  random AXI4 master with a reference memory, which checks the slave's side
                     of AXI, for tb_tl_from_axi
    example_soc_master.sv  one master of example_soc with its scoreboard, for tb_example_soc
examples/          the workspace member `tilelink-examples`, not exported
  rtl/             example_soc, an interconnect of every module, and its package
syn/               the workspace member `tilelink-syn`, the flow of synthesis.md
formal/            the workspace member `tilelink-formal`: proof harnesses and `tilelink.sby`
  rtl/             the synthesis wrappers, syn_tl_<module>.sv
```

## Running

```
just test                    # every test point
just test xbar               # the points whose name holds `xbar`
just test xbar --seeds 8     # each under 8 random seeds
just lint                    # astli fmt --check, lint, check of every point
just fmt                     # astli fmt
just formal                  # the proofs but the slow ones; `just formal cut` those of `cut`
just formal-all              # every proof
astli test --workspace --list  # the points
astli test --workspace --exact 'tb_tl_xbar[Level=UL]' --seed 7 --nocapture  # one run, with its output
```

Every `tb_*` module is marked `(* astli_test *)`, so `astli test` finds it without a list.
`tb_tl_cut` sweeps `NumCuts` with `astli_sweep`, one point per value, such as
`tb_tl_cut[NumCuts=3]`. Several sweeps in one test give one point per combination, e.g.
`tb_tl_atomics[DataWidth=8,Bursts=1,Narrow=0]`. A run's seed comes from its point name, or from `--seed` or `--seeds`, and
reaches `$urandom` through `+verilator+seed`, so the testbenches set no seed of their own. A failure
prints the command that repeats it.

Builds go to `.astli/build/`.

Each testbench runs all its phases, including the ones that inject errors, in one simulation.
Clock, reset and timeout come from chlotzli's `chl_tb_clk_rst` (feature `vip`, which only
`tilelink-test` enables): a run that exceeds its `MaxCycles` fails. One that loops without advancing time
runs into `[test] timeout` in `test/astli.toml`. To let error phases run,
`tl_assert` has `Fatal = 0` (log and count instead of stopping), and `tl_sim_mem` has `inject_i`
(corrupt one read response).

## Testbenches

| Testbench | Checks |
|---|---|
| `tb_tl_assert` | The checker accepts legal traffic and flags each kind of violation, an atomic and an Intent only on a link without them; the config constructors, `tl_level`, `tl_cfg_valid` and `tl_cfg_fits` |
| `tb_tl_driver` | Random master and slave produce legal traffic with 4 in flight, out of order |
| `tb_tl_scoreboard` | Scoreboard and `tl_sim_mem` agree with 4 requests in flight, answered out of order, and catch a corrupted read |
| `tb_tl_cut` | `tl_cut` with 0, 1 and 3 cuts (one point each) loses no beats, keeps data intact, and adds exactly `NumCuts` cycles per channel |
| `tb_tl_err_slv` | `tl_err_slv` on TL-UH (bursts up to exactly `MaxSize`) and TL-UL: denies every request, marks data beats corrupt, and sends the right number of beats per message |
| `tb_tl_demux` | `tl_demux` on TL-UH and TL-UL, with three memories and an error slave: data correct, every port used, select held during A bursts, D bursts not interleaved |
| `tb_tl_mux` | `tl_mux` on TL-UH and TL-UL, with four masters on one memory: data correct per port, responses back on the right port, A bursts not interleaved |
| `tb_tl_xbar` | `tl_xbar` 3x3 on TL-UH and TL-UL (one point each): data correct, every master reaches every memory, unmapped requests denied or sent to the default port, no latency |
| `tb_tl_source_remap` | `tl_source_remap` with 1, 3 and 8 IDs, on TL-UH and TL-UL (one point each), behind a 4-port `tl_mux` on an out-of-order memory: data correct per port, at most `NumIds` in flight and A stalls when all are taken. A second remapper on `tl_comb_slave` gets responses in the cycle of the first A beat, and (TL-UH) Put bursts acked before their last beat |
| `tb_tl_fifo` | `tl_fifo` with depth 0, 1 and 4 (one point each) on a memory that holds two requests: data correct, each FIFO fills to exactly its depth, latency 1 per channel (0 for wires) |
| `tb_tl_cdc` | `tl_cdc` with the manager clock at 3.1, 10.3 and 27 ns against 10 ns (one point each): data correct, checkers silent in both domains, no beat lost |
| `tb_tl_isolate` | `tl_isolate` with and without `Terminate`, on TL-UH and TL-UL (one point each), with `isolate_i` raised and dropped at random, at times before `isolated_o` follows, and random bits on the manager port's inputs while isolated. On an out-of-order memory with a scoreboard: data correct, and a request denied exactly if taken while isolated, which only `Terminate` does. On `tl_comb_slave`: checkers silent, and (TL-UH) isolated only once a Put burst acked on its first beat is in. For both (`tl_isolate_chk`): isolated out of reset and only with nothing in flight on the manager port, its outputs zero then, no new message there while a change is pending, beats passed through in the same cycle otherwise, and each isolation within 200 cycles |
| `tb_tl_fragmenter` | `tl_fragmenter` splitting 32-byte bursts to 4 and 8 bytes, and as wires (one point each). On an out-of-order memory: data correct, every message the right number of fragments. On a slave that denies 20% of responses, each from a random sink, with every opcode, so large atomics are denied while the master stalls D, and A between beats: a response is denied or corrupt exactly if a fragment was, a Get's fragments from different sinks go back as one burst, and some large atomic is answered before its last A beat. On `tl_comb_slave`: same-cycle responses and early Put acks. A 32-byte Get, Put and Intent each take `2**(5 - MaxSize)` fragments and one response; a 32-byte atomic gets 8 denied, corrupt beats and never reaches the slave |
| `tb_tl_atomics` | `tl_atomics` on 4- and 8-byte buses, with and without bursts, with atomics up to a bus word or up to half of one, so the ALU takes one of two slices (one point each), in front of an out-of-order memory: bursts pass through, atomics larger than a beat come back denied; random traffic with every opcode and parameter, every atomic's old value and effect checked by the scoreboard, no atomic at the memory (its checkers take `tl_atomics_cfg(Cfg)`), and Intents reach it. At the memory (`tl_atomics_order_chk`), no Put in flight when an atomic's Get is sent and no overlapping Put before its Put is answered, while other traffic passes. A third adapter with overlapping addresses and no scoreboard: the same order check, and overlapping Puts must wait. Breaking the overlap compare or the Put drain fails every point. Behind a second adapter, `tl_err_slv`: everything denied, and no Put after a denied Get. Directed: signed and unsigned MIN/MAX, and an add that must not carry across byte lanes |
| `tb_tl_to_mem` | `tl_to_mem` on `mem_model`, on TL-UH (bursts up to exactly `MaxSize`) and TL-UL: data correct for all opcodes of the level, atomics done on the memory and those larger than a bus word denied, credit and descriptor limits reached, one beat per cycle with an ideal memory |
| `tb_tl_uh_to_ul` | `tl_uh_to_ul` on 4- and 8-byte buses with 32-byte bursts (one point each). On an out-of-order TL-UL memory with a scoreboard: every TL-UH opcode correct, large atomics denied, every Intent answered with a HintAck, and the TL-UL checker silent, so no burst, atomic or Intent reaches the memory. On `tl_comb_slave`: checkers silent. Directed: a 32-byte Put and Get take 8 or 4 single beats at the memory, a 32-byte Intent none, an atomic a Get and a Put. The manager port fits a TL-UL port (`TL_ASSERT_FITS`), and a second converter on the TL-UL link is wires |
| `tb_tl_downsizer` | `tl_downsizer` from 16 bytes to 8 and 4, on TL-UH with bursts up to 64 bytes and on TL-UL (one point each). Through `tl_atomics` into an out-of-order memory with a scoreboard: data, byte lanes and atomics' old values correct, atomics larger than the narrow bus denied. On a slave that denies 20% of responses and marks 10% of other data beats corrupt: a wide D beat is corrupt exactly if one of its narrow beats is. On it and on `tl_comb_slave`: checkers silent. On every path each message is the same on both sides, and every beat is split or gathered into the right number. Directed: the largest Put and Get move one narrow beat per cycle |
| `tb_tl_upsizer` | `tl_upsizer` from 4 bytes to 8 and 16, on TL-UH with bursts up to 64 bytes and on TL-UL (one point each). Into an out-of-order memory (TL-UH: through `tl_atomics`) with a scoreboard: data, byte lanes and atomics' old values correct, narrow bursts of atomics included, atomics larger than the wide bus denied. With 10% of A data beats corrupt, on a slave that denies 20% of responses and marks 10% of other data beats corrupt: a wide A beat is corrupt exactly if one of its narrow beats is, and a narrow D beat exactly if its wide beat is. On `tl_comb_slave`: each narrow D beat is the right slice of the wide one, also for a response in the cycle of its request. On every path each message is the same on both sides, and every beat is gathered or split into the right number. Directed: the largest Put and Get move one narrow beat per cycle |
| `tb_tl_width_conv` | `tl_width_conv` from 8 bytes to 2, 8 and 32, on TL-UH with bursts up to 32 bytes and on TL-UL (one point each), on an out-of-order memory with a scoreboard: data correct, checkers silent, every message the number of beats its size takes on the manager port's bus |
| `tb_tl_to_axi` | `tl_to_axi` on `axi_mem_model`, on TL-UH (bursts up to 8 beats, atomics up to 8 bytes) and TL-UL, every source in flight: data correct for all opcodes of the level, with random stalls on every AXI channel, responses of different IDs out of order with their R beats interleaved, several reads in flight on their one ID and atomic R beats inside read bursts; one AXI transaction per message, an atomic per atomic, Intents answered without one; requests to the error window denied; the AXI master rules kept (valid held, `last`, strobes, an atomic's ID otherwise idle). TL-UH, no stalls: 8-beat Get and Put at one beat per cycle, the AXI request in the cycle of the first A beat |
| `tb_tl_from_axi` | `tl_from_axi` from `axi_rand_master`, to TL-UH (messages up to 64 bytes, atomics) and TL-UL (no atomics), behind it a `tl_atomics` and an out-of-order `tl_sim_mem`, a `tl_err_slv` and a `tl_comb_slave` by address: R data on every requested byte, R and B order per ID, `last` and responses correct for INCR (unaligned, narrow), WRAP and FIXED bursts and every atomic, with two IDs and several transactions in flight on each, random stalls everywhere, and responses in the cycle of their request; atomics the bridge refuses and accesses to the error window get SLVERR and have no effect. TL-UH, no stalls: an aligned 8-beat read and write are one message each, at one beat per cycle |
| `tb_tl_axi_typedef` | The AXI structs of `tilelink/axi_typedef.svh`, named and anonymous, on 1-, 8- and 128-byte buses with 1- and 6-bit IDs (one point each): the widths and every field match `pulp-platform/axi`'s |
| `tb_example_soc` | `example_soc`, every module in three clock domains. Two CPUs, a DMA on its own clock and an accelerator send 1000 random requests each, with every opcode their links allow, into `mem_model` behind `tl_to_mem`, a scratchpad, and two peripherals on their own clock, all out-of-order `tl_sim_mem`s but the first. Scoreboards clean, with denied responses exactly for the disabled peripheral, the holes, and atomics larger than the peripherals' bus; `tl_uh_to_ul` answers every Intent in the peripheral window. Every master reaches every region, and the bound checkers on every link inside stay silent |

These were checked by breaking the DUT or the VIP. `tb_tl_cut`: bypassing the cuts fails the latency
check, and flipping a data bit fails the scoreboard. `tb_tl_err_slv`: clearing `denied` or
`corrupt`, or sending the wrong number of A or D beats, fails a check or times out.
`tb_tl_scoreboard`: matching responses to the oldest request instead of by source fails every seed.
`tb_tl_demux`: dropping the A or D burst lock fails the checkers and the scoreboard, and taking
`a_ready` from the wrong port deadlocks into the timeout. `tb_tl_mux`: dropping the A burst lock or
the port bits in the source, routing D by the wrong source bits, or taking `d_ready` from the wrong
port each fails. The last one needs `MaxDStall`: masters that always take D hide it. `tb_tl_xbar`:
ignoring the default port, not routing unmapped requests to the error slave, or miswiring the links
between demuxes and muxes each fails. `tb_tl_to_mem`: dropping the beat offset from the address, the
credit limit, the reads per Get beat, or the descriptor FIFO's full check each fails.
`tb_tl_source_remap`: not stalling when all IDs are taken, not holding the ID during an A burst,
freeing it on the first D beat, freeing it before taking it in the same cycle, reading the table for
a response that arrives with its request, or ignoring the ID when reading the table each fails.
`tb_tl_fifo`: wires on D, one entry too many on A, or a D FIFO that drops beats each fails.
`tb_tl_cdc`: clocking either side of a FIFO from the wrong domain, or a D FIFO that drops beats,
each fails. `tb_tl_isolate`: isolating without waiting for messages in flight, an A burst or a D
burst, a counter too narrow for one message per source, counting every A beat, cutting an A burst,
letting new messages through or taking them while a change is pending, not zeroing the manager port,
passing its response through while isolated, leaving reset not isolated, or (`Terminate`) not
sending requests to the error slave each fails. `tb_tl_fragmenter`: not waiting for the previous
fragment or for earlier requests, a missing address offset, not restoring the response size, not
merging acks, dropping an earlier fragment's denial, a Get's `denied` changing mid-burst, treating D
as the split message's before its first fragment may go, or forwarding or not marking corrupt an
oversized atomic, a Get's later fragments passing their own `sink`, or an oversized atomic's
response going on past its last beat each fails. `tb_tl_atomics`: a wrong ALU operation, an unsigned
compare for MIN, no sign-bit flip, the ALU always on the first slice of the word (only the narrow
points), returning the new value, skipping the Put, writing after a denied Get, a denied response
without `corrupt`, forwarding Intent, not waiting for earlier requests before an atomic, sending an
oversized atomic to the slave, not taking all its beats, or counting requests in flight by beat each
fails. `tb_tl_downsizer`: not copying a narrow D beat into every slice, a missing address offset or
beat step in the A slice, taking later slices from the master instead of the register, splitting
beats without data, taking the master's A beat or sending a D beat before the last slice, not
gathering D beats, or dropping the corrupt of an earlier narrow beat each fails. Loading the
register on every slice fails only `Ratio = 4`, since with two slices the register is never read
again. `tb_tl_upsizer`: a missing address offset or beat step in the A slice, gathered mask bits
outside the message, a Get's mask gathered instead of computed, dropping the corrupt of an earlier
narrow beat, sending the wide A beat before the last narrow one, not gathering A beats, never
writing the offset table, no bypass for a response in the cycle of its request, taking later D
slices or their offset from the slave instead of the register, a missing beat step in the D slice,
or taking the slave's D beat on every slice each fails. All but the address offset, the table and
the bypass fail only on TL-UH, since on TL-UL every message is one beat on both sides.
`tb_tl_width_conv`: taking the upsizer's config for a downsize fails the TL-UL downsize point; on
TL-UH the two are the same. Beat counters one bit narrower than `MaxSize` needs fail `tb_tl_err_slv`
and `tb_tl_to_mem`, and treating TL-UH links as single-beat fails every module with burst logic. A
random master that ignores `MaxSize` fails the TL-UL points through the checkers, and a checker that
bounds the size by `SizeWidth` instead fails `tb_tl_assert`. A checker that ignores `Cfg.Atomics` or
`Cfg.AtomicSize` fails `tb_tl_assert`, and a `tl_hint_term` whose wires drop the response fails
`tb_tl_uh_to_ul`. Dropping the single-beat tie-offs changes no behaviour, only area, which `just
syn` measures. `tb_example_soc`: sending the disabled peripheral's range to a peripheral fails the
scoreboard, clocking the peripheral crossbar or the DMA's width converter from the system clock
fails a bound checker, and a scratchpad link that allows 32-byte messages stops elaboration at
`TL_ASSERT_FITS`. `tb_tl_axi_typedef`: swapping two AW fields of the same width fails. `tb_tl_to_axi`: AND without the
inverted operand, MIN as an unsigned minimum, AW and W from the A port instead of the held beat,
an atomic's R sent on D, two atomics at once, `last` on every W beat, a read's size from the B
channel's ID, a B between the beats of a read burst, reads on their source's ID, the read
FIFO popped on every R beat, or a read's source taken from its R beat's ID each fails. `tb_tl_from_axi`: CLR without the inverted operand, SMIN as an
unsigned minimum, AtomicCompare or a big-endian ADD sent on, an unaligned burst not aligned down,
FIXED or WRAP bursts as INCR, messages larger than the beats left, Gets without buffer room, a
source that changes within a Put burst, strobes ignored, no bypass for a response in the cycle of
its request, a read's or a write's error dropped, B before every message of its write is answered,
or `last` on every R beat each fails.

## Open items

- Check `param` values in `tl_assert`.
- Functional coverage, e.g. counters in the monitor.
- X checks: run with `--x-assign unique --x-initial unique`.
- No harness proves `tl_uh_to_ul` itself, only its three stages; `tb_tl_uh_to_ul` tests the chain.
- `fv_tl_atomics` does not prove the order at the slave, which `tl_atomics_order_chk` checks in
  `tb_tl_atomics`: no write to an atomic's bytes between its Get and its Put.
- `fv_tl_to_mem` checks reads and writes on TL-UH for 12 cycles only: neither PDR nor rIC3 proves
  them within 20 minutes.
- `fv_tl_cdc` checks the protocol for a bounded number of steps only; its proofs cover the channels.
- `tb_tl_assert` has no phase for `d_size_corresponds`: a checker without it still passes.
- The AXI ports of `tl_to_axi` and `tl_from_axi` have no protocol checker; only the test models
  check them.

## References

- TileLink spec 1.9.3 (`.references/tilelink_spec_1.9.3.pdf`, Markdown copy in
  `.references/tilelink_spec_1.9.3.md`)
- PULP `axi_test.sv` (driver idiom) and `axi_chan_compare.sv`
- OpenTitan `tlul_assert.sv`
