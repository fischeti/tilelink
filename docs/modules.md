# TileLink Modules

TL-UL and TL-UH RTL in `rtl/`. All modules use struct ports from `include/tilelink/typedef.svh`.

## Link configs

A `tl_pkg::tl_cfg_t` describes one link. Every module takes `Cfg`, the link on its subordinate
port. Where the manager port's link differs, the module derives it as `MstCfg`, and
`tl_pkg::tl_<module>_cfg(Cfg, ...)` gives the same config to the parent.

| Field | Kind | Meaning |
|---|---|---|
| `DataWidth`, `AddrWidth`, `SizeWidth`, `MstWidth`, `SlvWidth` | Shape | Field widths; they set the struct types |
| `MaxSize` | Contract | Largest message, log2 bytes; at least a bus word |
| `Atomics` | Contract | The master may send `ArithmeticData` and `LogicalData` |
| `AtomicSize` | Contract | Largest atomic, log2 bytes; at most `MaxSize`, 0 without atomics |
| `Hints` | Contract | The master may send `Intent` |

The contract says what the master may send. It never changes the types, only checks and unused
logic: beat counters are tied to zero on a link without bursts, and an adapter with nothing to
remove is wires. `tl_level(cfg)` is TL-UL for a link without bursts, atomics and hints.

Build the config of a master's link with a constructor, and derive the rest:

```systemverilog
localparam tl_cfg_t Cfg     = tl_uh_cfg(.data_width(8), .max_size(6), .mst_width(2)); // 64 B bursts
localparam tl_cfg_t XbarCfg = tl_mux_cfg(Cfg, NumMasters);  // manager ports of the xbar
localparam tl_cfg_t UlCfg   = tl_uh_to_ul_cfg(XbarCfg);     // after a tl_uh_to_ul
tl_ul_cfg(.data_width(4), .mst_width(2))                    // TL-UL: single beats, SizeWidth 2
tl_uh_cfg(.data_width(8), .max_size(6), .atomics(1'b0))     // a master that sends no atomics
tl_uh_cfg(.data_width(64), .max_size(6), .atomic_size(3))   // 64-bit atomics on a 512-bit bus
```

`SizeWidth` is the smallest that holds `MaxSize`, unless `size_width` is given. `AtomicSize` is
`MaxSize` unless `atomic_size` is given.

A slave or bridge whose config is not derived from the link's checks the connection with
`` `TL_ASSERT_FITS(name, LinkCfg, PortCfg) `` from `tilelink/assertions.svh`. It stops elaboration
unless `tl_cfg_fits`: the same shape, and no larger message, atomic or hint than the port takes.
In simulation, the bound `tl_assert` checks that each link keeps to its config.

| Manager port's link | Modules |
|---|---|
| Same as `Cfg` | `tl_cut`, `tl_fifo`, `tl_cdc`, `tl_demux`, `tl_isolate` |
| Other shape | `tl_mux`, `tl_xbar`, `tl_source_remap` (`MstWidth`); `tl_downsizer`, `tl_upsizer`, `tl_width_conv` (`DataWidth`) |
| Other contract | `tl_fragmenter` (`MaxSize`), `tl_atomics`, `tl_hint_term`, `tl_uh_to_ul` |
| None | `tl_err_slv`, `tl_to_mem`: they take every link |
| AXI4 (`tl_axi_pkg::axi_cfg_t`) | `tl_to_axi`: `tl_axi_pkg::tl_to_axi_cfg(Cfg)` |
| TileLink from AXI4 (`Cfg` is an `axi_cfg_t`) | `tl_from_axi`: `tl_axi_pkg::tl_from_axi_cfg(Cfg, MaxSize, NumTags, Atomics)` |

Verification status lives in [verification.md](verification.md).

## Done

| Module | What it does |
|---|---|
| `tl_pkg` | Config struct and constructors, opcodes, beat and config helpers |
| `tl_axi_pkg` | AXI4 config struct (`axi_cfg`) and the burst and response encodings, for the AXI bridges. The structs of `tilelink/axi_typedef.svh` have the layout of `pulp-platform/axi`'s |
| `tl_cut` | `NumCuts` register stages per channel; 0 is wires |
| `tl_err_slv` | Denies every request |
| `tl_burst_lock` | Tracks a burst on one channel and holds a select for it |
| `tl_demux` | One port to `NumPorts`, routed by a select input |
| `tl_mux` | `NumPorts` to one, port index in the upper source bits |
| `tl_xbar` | Address-decoded crossbar from demuxes, error slaves and muxes; no registers on its paths |
| `tl_to_mem` | To an SRAM-style interface (`req/gnt`, `rvalid/rdata`). On a link with atomics, a `tl_atomics` in front does them |
| `tl_source_remap` | Maps a wide source onto `NumIds` IDs from a table; at most `NumIds` in flight |
| `tl_fifo` | FIFO of `ADepth` beats on A and `DDepth` on D; 0 is wires |
| `tl_cdc` | Clock-domain crossing, one gray-code FIFO of `Depth` beats per channel |
| `tl_isolate` | Isolates the manager port, e.g. for a slave that is reset or powered down: on `isolate_i`, holds new requests until those in flight finish, then raises `isolated_o` and zeroes the manager port's outputs and ignores its inputs. Requests wait meanwhile, or with `Terminate` are denied. No latency |
| `tl_fragmenter` | Splits Get, Put and Intent above `MaxSize` into aligned fragments, one in flight, and merges the responses; denies atomics above `MaxSize`. A round trip per fragment: for TL-UL or small-burst slaves, not bandwidth |
| `tl_atomics` | For a slave without atomics (`tl_atomics_cfg(Cfg)`): turns single-beat atomics into Get, ALU and Put, and denies larger ones. The ALU is `AtomicSize` wide, at most a bus word. Get, Put and Intent pass through, bursts included. An atomic waits for earlier Puts, then holds only Puts that overlap it; one atomic at a time |
| `tl_hint_term` | For a slave without hints (`tl_hint_term_cfg(Cfg)`): answers each Intent with a HintAck between the slave's D messages; one held at a time. In front of an address decoder, it also answers Intents for unmapped addresses, which the decoder would deny |
| `tl_uh_to_ul` | TL-UH to TL-UL: `tl_hint_term`, `tl_fragmenter` to one beat, then `tl_atomics`. Manager port config `tl_uh_to_ul_cfg(Cfg)`. A stage with nothing to do is wires. Like `tl_hint_term`, it answers Intents for every address |
| `tl_downsizer` | To a narrower data bus, at full rate: splits wide A beats into narrow ones and gathers narrow D beats. Messages stay the same; one larger than the narrow bus becomes a burst, so the manager port (`tl_downsizer_cfg(Cfg, MstDataWidth)`) has bursts. Add `tl_uh_to_ul` for a TL-UL slave |
| `tl_upsizer` | To a wider data bus, at full rate: gathers narrow A beats into wide ones and splits wide D beats. Messages stay the same; a table of each source's slice offset picks the D lanes. Manager port config `tl_upsizer_cfg(Cfg, MstDataWidth)`: `MaxSize` at least the wide bus word |
| `tl_to_axi` | To an AXI4 slave: Get to AR, Put to AW and W, atomics to one AtomicLoad or AtomicSwap at a time, Intents answered by a `tl_hint_term`. All reads share one ID, so they come back in order and never interleave; a FIFO of sources answers them. Writes and atomics use the source as the ID, with one more bit. An error response denies the message. The request is held once taken, so the AXI channels keep valid until ready, without latency. Messages of at most 4 KiB and 256 beats, atomics of at most 8 bytes in one beat |
| `tl_from_axi` | From an AXI4 master: splits each burst (INCR, WRAP, FIXED, narrow, unaligned) into aligned messages of at most `MaxSize`, a TileLink beat per AXI beat; atomic loads, stores and swaps to TileLink atomics, AtomicCompare and big-endian arithmetic to SLVERR. R in AR order and B in AW order for all IDs, so any number of transactions per ID are in flight: read data waits in a buffer of `RdBufBeats` beats, taken when the Get goes out, so D is never stalled. `NumTags` messages and `NumWrTxn` writes in flight, one transaction split at a time. The TileLink side must keep messages to one address in order |
| `tl_width_conv` | `tl_downsizer`, `tl_upsizer` or wires, picked by the two widths. Manager port config `tl_width_conv_cfg(Cfg, MstDataWidth)` |

## Planned

### Endpoints and bridges

- **`tl_to_reg`**: TL-UL to a simple register interface.
