# tilelink

SystemVerilog building blocks for TileLink (TL-UL and TL-UH): crossbars, width converters,
adapters, protocol bridges, and verification components. TL-C is out of scope.

## Principles

This library is built around two goals: keeping interconnect configuration concise, and catching
integration errors at elaboration time instead of in simulation. Rather than repeating widths and
protocol flags on every module, you configure the links with `tl_pkg::tl_cfg_t` and let each
module derive its ports and outgoing link from there.

### How it works

A `tl_cfg_t` describes two things about a link:

- **Widths**: data, address, size, source, and sink widths.
- **Capabilities**: what the master is allowed to send (maximum message size `MaxSize`, atomics
  `Atomics` up to `AtomicSize`, and hints `Hints`). A link with no bursts, atomics, or hints is TL-UL; anything beyond
  that is TL-UH.

Each module takes its subordinate (input) link config via the `Cfg` parameter. From `Cfg`, the
module constructs its port struct types, validates its own parameters, and computes its manager
(output) link config (`MstCfg`). In the parent module, you compute that same output config with
`tl_pkg::tl_<module>_cfg(Cfg, ...)` and pass it as `Cfg` to the next module in the path. This forms
a chain of configs starting from the masters:

```
tl_uh_cfg(...)  ->  tl_mux_cfg(...)  ->  tl_uh_to_ul_cfg(...)
  master link        after the xbar       after the converter
```

As a link passes through the fabric, modules transform its config:

- **Width and ID transforms**: `tl_mux` and `tl_xbar` widen the source ID; `tl_downsizer` and
  `tl_upsizer` change the data width.
- **Capability adapters**: `tl_fragmenter` lowers `MaxSize`, `tl_atomics` strips atomics,
  `tl_hint_term` terminates hints, and `tl_uh_to_ul` handles all three. If a link already satisfies
  what an adapter enforces, the adapter reduces to pass-through wires.

At the endpoint, a slave has its own `PortCfg` describing what it supports.
`` `TL_ASSERT_FITS(name, LinkCfg, PortCfg) `` verifies at elaboration time that the incoming link
config is compatible: the widths must match, and the link cannot allow larger messages, atomics, or
hints than the slave accepts. (`tl_to_mem` and `tl_err_slv` accept any valid link config, so they
do not need this check.)

While `tl_cfg_t` enforces compatibility statically at elaboration, the `checks` feature enforces it
dynamically in simulation by binding `tl_assert` onto every port. In addition to standard TileLink
protocol rules, `tl_assert` checks that traffic actually obeys the link's config (for example,
flagging an atomic transaction on a link configured without atomics).

### Building a network

1. **Define master configs** using `tl_ul_cfg` or `tl_uh_cfg` (specifying widths and, for TL-UH,
   the maximum message size).
2. **Propagate configs through modules**: pass the incoming config as `Cfg` to each module, and
   compute the outgoing config with `tl_<module>_cfg(...)`. Declare link signals using
   `` `TL_REQ_T(Cfg) `` and `` `TL_RSP_T(Cfg) ``.
3. **Check endpoints**: for custom slaves, add `` `TL_ASSERT_FITS(name, LinkCfg, PortCfg) `` to
   verify that the arriving link matches the slave's `PortCfg`.
4. **Insert adapters where needed** if a link does not fit a slave:

   | Limitation on the slave | Adapter to insert |
   |---|---|
   | Single-beat only, or smaller max size | `tl_fragmenter` |
   | No atomics | `tl_atomics` |
   | No hints | `tl_hint_term` |
   | TL-UL only (none of the above) | `tl_uh_to_ul` |
   | Different data bus width | `tl_width_conv` |
   | Fewer source ID bits | `tl_source_remap` |

Because `tl_xbar` uses a single `Cfg` for all subordinate ports, configure the crossbar for what the
masters can send and place any needed adapters downstream between the crossbar and slower or
narrower slaves.

## Example

Here is a small example with two CPUs, a memory, and a TL-UL register block:

```systemverilog
`include "tilelink/typedef.svh"
`include "tilelink/assertions.svh"

module my_bus
  import tl_pkg::*;
#(
  localparam int unsigned NumCpus = 2,
  // The CPUs' links: 4-byte bus, bursts up to 64 bytes, atomics and hints.
  localparam tl_cfg_t CpuCfg = tl_uh_cfg(.data_width(4), .max_size(6), .mst_width(2)),
  // Behind the crossbar: the source also holds the CPU's index.
  localparam tl_cfg_t BusCfg = tl_mux_cfg(CpuCfg, NumCpus),
  // Behind the converter: one beat per message, no atomics, no hints.
  localparam tl_cfg_t RegCfg = tl_uh_to_ul_cfg(BusCfg),
  // What the register block was built for, written by hand.
  localparam tl_cfg_t RegPortCfg = tl_ul_cfg(.data_width(4), .mst_width(3), .size_width(3)),
  localparam type cpu_req_t = `TL_REQ_T(CpuCfg),
  localparam type cpu_rsp_t = `TL_RSP_T(CpuCfg),
  localparam type bus_req_t = `TL_REQ_T(BusCfg),
  localparam type bus_rsp_t = `TL_RSP_T(BusCfg),
  localparam type reg_req_t = `TL_REQ_T(RegPortCfg),
  localparam type reg_rsp_t = `TL_RSP_T(RegPortCfg)
) (
  input  logic                   clk_i,
  input  logic                   rst_ni,
  input  cpu_req_t [NumCpus-1:0] cpu_req_i,
  output cpu_rsp_t [NumCpus-1:0] cpu_rsp_o,
  output bus_req_t               mem_req_o, // to a `tl_to_mem`, which takes every link
  input  bus_rsp_t               mem_rsp_i,
  output reg_req_t               reg_req_o, // to the TL-UL register block
  input  reg_rsp_t               reg_rsp_i
);
  // Stops elaboration unless the link fits the register block.
  `TL_ASSERT_FITS(reg, RegCfg, RegPortCfg)

  typedef enum int unsigned {
    MstMem = 0,
    MstReg = 1,
    NumMsts
  } mst_e;

  bus_req_t [NumMsts-1:0] bus_req;
  bus_rsp_t [NumMsts-1:0] bus_rsp;

  tl_xbar #(
    .Cfg          (CpuCfg),
    .NumSlvPorts  (NumCpus),
    .NumMstPorts  (NumMsts),
    .NumRules     (NumMsts),
    .RuleFirstAddr({32'h1000_0000, 32'h0000_0000}),
    .RuleLastAddr ({32'h1000_0fff, 32'h0000_ffff}),
    .RuleMstPort  ({1'(MstReg), 1'(MstMem)})
  ) i_xbar (
    .clk_i,
    .rst_ni,
    .slv_reqs_i           (cpu_req_i),
    .slv_rsps_o           (cpu_rsp_o),
    .mst_reqs_o           (bus_req),
    .mst_rsps_i           (bus_rsp),
    .en_default_mst_port_i('0),
    .default_mst_port_i   ('0)
  );

  assign mem_req_o       = bus_req[MstMem];
  assign bus_rsp[MstMem] = mem_rsp_i;

  tl_uh_to_ul #(
    .Cfg(BusCfg)
  ) i_uh_to_ul (
    .clk_i,
    .rst_ni,
    .slv_req_i(bus_req[MstReg]),
    .slv_rsp_o(bus_rsp[MstReg]),
    .mst_req_o(reg_req_o),
    .mst_rsp_i(reg_rsp_i)
  );
endmodule
```

If you omit `tl_uh_to_ul`, or if the register block has a 2-bit size field instead of 3, elaboration
fails with:

```
the link sends what the port does not take, or their widths differ
[failed: tl_pkg::tl_cfg_fits(RegCfg, RegPortCfg)]
```

A larger example, [`examples/rtl/example_soc.sv`](examples/rtl/example_soc.sv), uses every module:
two CPUs, a DMA in its own clock domain and an accelerator on a crossbar, in front of a main
memory, a scratchpad, and TL-UL peripherals in a slow clock domain. See
[examples/README.md](examples/README.md) for its topology.

## Modules

| Category | Modules |
|---|---|
| Fabric | `tl_xbar`, `tl_mux`, `tl_demux`, `tl_source_remap` |
| Buffers | `tl_cut`, `tl_fifo`, `tl_cdc` |
| Isolation | `tl_isolate` |
| Width conversion | `tl_downsizer`, `tl_upsizer`, `tl_width_conv` |
| Protocol adapters | `tl_fragmenter`, `tl_atomics`, `tl_hint_term`, `tl_uh_to_ul` |
| Endpoints | `tl_to_mem`, `tl_err_slv` |
| Bridges | `tl_to_axi`, `tl_from_axi` |

See [docs/modules.md](docs/modules.md) for details on each module and how its output config is
derived from `Cfg`. Type and assignment macros live in `include/tilelink/`: `` `TL_REQ_T(Cfg) ``
and `` `TL_RSP_T(Cfg) `` define the request/response structs, and `` `TL_TYPEDEF_ALL(prefix, Cfg) ``
generates named typedefs for the structs and their channel fields. For the AXI side of the
bridges, `tilelink/axi_typedef.svh` does the same from a `tl_axi_pkg::axi_cfg_t`
(`` `TL_AXI_REQ_T(Cfg) ``, `` `TL_AXI_TYPEDEF_ALL(prefix, Cfg) ``); its structs have the layout of
`pulp-platform/axi`'s, so they connect without a cast.

## Integration

Add the package to your `astli.toml`:

```sh
astli add https://github.com/fischeti/tilelink.git
```

<!-- Up to x-release-please-end, release-please sets every version to the next release's. -->
<!-- x-release-please-start-version -->

```toml
[dependencies]
tilelink = { git = "https://github.com/fischeti/tilelink.git", version = "0.2.0" }
```

This adds `rtl/`, the `include/` directory (so `` `include "tilelink/typedef.svh" `` works
directly), and the [chlotzli](https://github.com/fischeti/chlotzli) dependency.

Three optional features are disabled by default and intended for simulation only:

- `checks`: includes `tl_assert` and binds it onto every port of every `tilelink` module.
- `assert`: includes `tl_assert` alone, without the binds, to instantiate on your own ports.
- `vip`: includes testbench components (`tl_if`, random master/slave, monitor, scoreboard, and
  `tl_sim_mem`). See [docs/verification.md](docs/verification.md).

You can enable them unconditionally on the dependency:

```toml
[dependencies]
tilelink = { git = "https://github.com/fischeti/tilelink.git", version = "0.2.0", features = ["checks", "vip"] }
```

Or gate them behind a simulation feature in your own `astli.toml` so they stay out of synthesis:

```toml
[dependencies]
tilelink = { git = "https://github.com/fischeti/tilelink.git", version = "0.2.0" }

[features]
sim = { dependencies = ["tilelink/checks", "tilelink/vip"] }
```

<!-- x-release-please-end -->

A package's own runs turn on only its `default` features, and `[test] features` turns features on
for its tests alone, so naming `sim` there keeps the checks and the VIP out of every other top, such
as one for synthesis.

## Development

Requires `astli` >= 0.8, Verilator >= 5.050, and `just`.

```sh
just lint         # format check, lint, and compile check for all test targets
just test         # build and run all tests
just test xbar    # run tests matching `xbar`
just syn          # synthesize onto ASAP7, see docs/synthesis.md
```

See [docs/verification.md](docs/verification.md) for details on the protocol checker, testbench
components, and test coverage.

Commits run the hooks in `.pre-commit-config.yaml` (formatting, lint, design check,
[REUSE](https://reuse.software/) licensing, typos, the workflows' lint and actions lockfile, and a
[conventional commit](https://www.conventionalcommits.org/) message). CI runs `just lint`, `just
test` and the commit hooks on every file. Install the hooks once with
[prek](https://github.com/j178/prek) or pre-commit:

```sh
prek install
gh extension install github/gh-actions-lock
```

CI runs every action at the commit `.github/workflows/actions.lock` records. After changing a
`uses:` line, run `gh actions-lock` to update it; Dependabot's updates do so themselves.

## License

Licensed under the [Solderpad Hardware License v2.1](https://solderpad.org/licenses/SHL-2.1/), a
wraparound of the Apache License 2.0; you may instead use it under Apache-2.0. See
[LICENSE](LICENSE). The repository follows the [REUSE](https://reuse.software/) specification: every
file states its copyright and license, and the license texts are in `LICENSES/`.
