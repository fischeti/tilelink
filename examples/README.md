# Examples

Designs built from the tilelink modules. `examples/` is the workspace member `tilelink-examples`;
a dependent of tilelink does not get it.

## `example_soc`

[`rtl/example_soc.sv`](rtl/example_soc.sv) is the interconnect of a small SoC, with every tilelink
module. [`rtl/example_soc_pkg.sv`](rtl/example_soc_pkg.sv) holds its link configs, each derived
from the masters' with the `tl_<module>_cfg` functions, and its address map. `TL_ASSERT_FITS`
checks that the converted DMA and accelerator links fit the crossbar, and that the scratchpad and
peripheral links fit their ports.

```mermaid
flowchart TB
  cpu0(["CPU 0, 8 B"]) --> xbar
  cpu1(["CPU 1, 8 B"]) --> xbar
  subgraph dma_domain [DMA clock]
    dma(["DMA, 16 B"]) --> dma_conv["tl_width_conv<br/>16 → 8 B"]
  end
  dma_conv --> dma_cdc[tl_cdc] --> xbar
  acc(["Accelerator, 4 B"]) --> acc_up["tl_upsizer<br/>4 → 8 B"] --> xbar
  xbar["tl_xbar<br/>4 × 3"]
  xbar -->|"0x8000_0000, 64 KiB"| mem_fifo[tl_fifo]
  mem_fifo --> mem_up["tl_upsizer<br/>8 → 16 B"] --> to_mem[tl_to_mem] --> sram[(SRAM)]
  xbar -->|"0x1000_0000, 16 KiB"| frag["tl_fragmenter<br/>to 16 B"]
  frag --> amo[tl_atomics] --> hint[tl_hint_term] --> spm[(Scratchpad)]
  xbar -->|"0x2000_0000, 64 KiB"| cut[tl_cut]
  cut --> remap["tl_source_remap<br/>2 IDs"] --> down["tl_downsizer<br/>8 → 4 B"]
  down --> ul[tl_uh_to_ul] --> periph_cdc[tl_cdc] --> pxbar
  subgraph periph_domain [Peripheral clock]
    pxbar["tl_xbar<br/>1 × 3"]
    pxbar -->|"+0x0000"| p0[(Peripheral 0)]
    pxbar -->|"+0x1000"| p1[(Peripheral 1)]
    pxbar -->|"+0x2000"| off["tl_err_slv<br/>disabled"]
  end
```

Rounded boxes are masters, and cylinders are slaves; both sit outside `example_soc`, on its ports.
Each crossbar denies addresses that no range covers.

`just test example_soc` runs [`tb_example_soc`](../test/tb/tb_example_soc.sv): random traffic from
every master into every region, with a scoreboard per master. `just syn example_soc` synthesizes
it, see [docs/synthesis.md](../docs/synthesis.md).
