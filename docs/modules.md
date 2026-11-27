# TileLink Modules

TL-UL and TL-UH RTL in `rtl/`. All modules use struct ports from `include/tilelink/typedef.svh`.
Verification status lives in [verification.md](verification.md).

## Done

| Module | What it does |
|---|---|
| `tl_pkg` | Config struct, opcodes, beat and config helpers |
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

## Planned

### Endpoints and bridges

- **`tl_to_reg`**: TL-UL to a simple register interface.
- **`tl_to_axi`**: TL-UH master port to AXI4: source to ID, Get to AR, Put to AW/W, atomics to
  ATOPs.
- **`axi_to_tl`**: AXI4 to TL-UH, the reverse.

### Adapters

- **`tl_fragmenter`**: splits bursts larger than a slave's maximum size and merges the responses.
  Also connects TL-UH masters to TL-UL slaves.
- **`tl_width_conv`**: up- and downsizer between data widths.
- **`tl_atomics`**: turns `ArithmeticData`/`LogicalData` into Get and Put for slaves without
  atomics.
