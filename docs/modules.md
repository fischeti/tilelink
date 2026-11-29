# TileLink Modules

TL-UL and TL-UH RTL in `rtl/`. All modules use struct ports from `include/tilelink/typedef.svh`.

Every module takes a link config `Cfg`. Build it with `tl_pkg::tl_ul_cfg` or `tl_pkg::tl_uh_cfg`:

```systemverilog
tl_ul_cfg(.data_width(4), .mst_width(2))                 // single beats, SizeWidth 2
tl_uh_cfg(.data_width(8), .size_width(3))                // bursts up to 128 B
tl_uh_cfg(.data_width(8), .size_width(4), .max_size(6))  // 4-bit size field, bursts up to 64 B
```

`MaxSize` (log2 bytes of the largest message) sizes the beat counters. On a link without bursts
(TL-UL) the counters are tied to zero.
Verification status lives in [verification.md](verification.md).

## Done

| Module | What it does |
|---|---|
| `tl_pkg` | Config struct and constructors, opcodes, beat and config helpers |
| `tl_cut` | `NumCuts` register stages per channel; 0 is wires |
| `tl_err_slv` | Denies every request |
| `tl_burst_lock` | Tracks a burst on one channel and holds a select for it |
| `tl_demux` | One port to `NumPorts`, routed by a select input |
| `tl_mux` | `NumPorts` to one, port index in the upper source bits |
| `tl_xbar` | Address-decoded crossbar from demuxes, error slaves, cuts and muxes |
| `tl_to_mem` | TL-UH to an SRAM-style interface (`req/gnt`, `rvalid/rdata`); atomics denied |
| `tl_source_remap` | Maps a wide source onto `NumIds` IDs from a table; at most `NumIds` in flight |
| `tl_fifo` | FIFO of `ADepth` beats on A and `DDepth` on D; 0 is wires |
| `tl_cdc` | Clock-domain crossing, one gray-code FIFO of `Depth` beats per channel |
| `tl_fragmenter` | Splits Get, Put and Intent above `MaxSize` into aligned fragments, one in flight, and merges the responses; denies atomics above `MaxSize`. A round trip per fragment: for TL-UL or small-burst slaves, not bandwidth |
| `tl_atomics` | TL-UH to TL-UH, for a slave without atomics: turns single-beat atomics into Get, ALU and Put, and denies larger ones. Get, Put and Intent pass through, bursts included. An atomic waits for earlier Puts, then holds only Puts that overlap it; one atomic at a time |
| `tl_hint_term` | TL-UH to TL-UH, for a slave without hints: answers each Intent with a HintAck between the slave's D messages; one held at a time |
| `tl_uh_to_ul` | TL-UH to TL-UL: `tl_hint_term`, `tl_fragmenter` to one beat, then `tl_atomics`. Manager port config `tl_uh_to_ul_cfg(Cfg)` |
| `tl_downsizer` | To a narrower data bus, at full rate: splits wide A beats into narrow ones and gathers narrow D beats. Messages stay the same; one larger than the narrow bus becomes a burst, so the manager port (`tl_downsizer_cfg(Cfg, MstDataWidth)`) is TL-UH. Add `tl_uh_to_ul` for a TL-UL slave |
| `tl_upsizer` | To a wider data bus, at full rate: gathers narrow A beats into wide ones and splits wide D beats. Messages stay the same; a table of each source's slice offset picks the D lanes. Manager port config `tl_upsizer_cfg(Cfg, MstDataWidth)`: the same level, TL-UL's largest size grown to the wide bus word |
| `tl_width_conv` | `tl_downsizer`, `tl_upsizer` or wires, picked by the two widths. Manager port config `tl_width_conv_cfg(Cfg, MstDataWidth)` |

## Planned

### Endpoints and bridges

- **`tl_to_reg`**: TL-UL to a simple register interface.
- **`tl_to_axi`**: TL-UH master port to AXI4: source to ID, Get to AR, Put to AW/W, atomics to
  ATOPs.
- **`axi_to_tl`**: AXI4 to TL-UH, the reverse.
