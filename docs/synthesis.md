# Synthesis

`just syn [filter]` synthesizes the `[top.*]` tables of `syn/astli.toml` onto ASAP7 and prints
area and timing per point. A point is named after its module and parameters, as in the results. It
is a check for long paths and for area that grows faster than expected, not a signoff flow: no
placement, no wires, an ideal clock.

## Setup

- yosys with the yosys-slang plugin, e.g. from OSS CAD Suite.
- OpenSTA's `sta`, built from source.
- The ASAP7 RVT TT liberty files from OpenROAD-flow-scripts (`flow/platforms/asap7/lib/NLDM`:
  `AO`, `OA`, `INVBUF`, `SIMPLE` and `SEQ`), unpacked into one directory, named in `ASAP7_LIB`.

`yosys` and `sta` come from the path, or from `YOSYS` and `STA`.

## Flow

`syn/` is a member of the workspace that depends on tilelink, so it builds tilelink as a dependent
gets it, without the checks. Each point is a wrapper `syn/rtl/syn_tl_<module>.sv` with the parameters
of its table. The wrapper builds the link config from integer parameters, by default a TL-UH link of
8 bytes, 64-byte messages, atomics, hints and 4 source bits, and instantiates the module.
`example_soc` is the interconnect of `examples/`, with every module and three clocks.

- `syn/synth.tcl`: yosys maps the wrapper for delay, with a 100 ps target, so that ABC buffers and
  sizes. It leaves out ABC's `dc2`, which turns parallel-prefix adders into ripple-carry ones.
- `syn/sta.tcl`: OpenSTA times the netlist as if a flop drove every input and took every output:
  inputs from a flop's `QN`, outputs into a flop's `D`, no input or output delay. A clock `X_clk_i`
  times the ports `X_*`, and `clk_i` the others.

Each column is the period that one path group needs, in ps: flop to flop inside the module
(reg→reg), input to flop (in→reg), flop to output (reg→out), and input to output (in→out). The
in→out paths add up when modules are chained. `build/syn/summary.json` names the ends of each
worst path, `build/syn/<point>/` holds the netlist and logs. Other ABC scripts move a point's
numbers by up to about 20%, so only larger differences say something about the RTL.

## Results

| Point | Area µm² | kGE | Flops | reg→reg | in→reg | reg→out | in→out |
|---|---|---|---|---|---|---|---|
| cut.NumCuts=1 | 264.9 | 4.54 | 400 | 219 | 160 | 183 | - |
| fifo.ADepth=2.DDepth=2 | 268.5 | 4.60 | 402 | 234 | 164 | 196 | - |
| cdc.Depth=4 | 574.6 | 9.85 | 832 | 337 | 179 | 217 | - |
| err_slv | 14.0 | 0.24 | 16 | 275 | 194 | 128 | - |
| isolate | 30.8 | 0.53 | 12 | 340 | 276 | 196 | 85 |
| isolate.Terminate=1 | 45.2 | 0.77 | 28 | 358 | 285 | 241 | 83 |
| demux.NumPorts=2 | 26.1 | 0.45 | 11 | 346 | 264 | 264 | 181 |
| demux.NumPorts=4 | 42.7 | 0.73 | 21 | 493 | 386 | 409 | 300 |
| demux.NumPorts=8 | 102.7 | 1.76 | 35 | 536 | 445 | 452 | 361 |
| mux.NumPorts=2 | 30.4 | 0.52 | 7 | 348 | 257 | 282 | 191 |
| mux.NumPorts=4 | 73.2 | 1.25 | 10 | 481 | 387 | 416 | 307 |
| mux.NumPorts=8 | 161.4 | 2.77 | 13 | 512 | 397 | 464 | 352 |
| xbar.NumSlvPorts=2.NumMstPorts=2 | 138.9 | 2.38 | 78 | 500 | 423 | 395 | 359 |
| xbar.NumSlvPorts=4.NumMstPorts=4 | 579.9 | 9.94 | 204 | 586 | 585 | 513 | 520 |
| xbar.NumSlvPorts=8.NumMstPorts=8 | 2270.8 | 38.94 | 544 | 738 | 721 | 649 | 632 |
| source_remap.NumIds=2 | 15.0 | 0.26 | 17 | 274 | 216 | 176 | 126 |
| source_remap.NumIds=4 | 22.7 | 0.39 | 28 | 310 | 228 | 205 | 193 |
| source_remap.NumIds=8 | 38.7 | 0.66 | 49 | 331 | 238 | 234 | 204 |
| source_remap.NumIds=16 | 71.0 | 1.22 | 90 | 365 | 245 | 264 | 260 |
| fragmenter.MstMaxSize=3 | 84.3 | 1.45 | 63 | 725 | 562 | 735 | 578 |
| atomics | 311.9 | 5.35 | 204 | 738 | 683 | 985 | 509 |
| atomics.DataWidth=64.MaxSize=6.AtomicSize=6 | 1999.4 | 34.28 | 1148 | 696 | 643 | 1186 | 489 |
| atomics.DataWidth=64.MaxSize=6.AtomicSize=3 | 591.4 | 10.14 | 252 | 672 | 615 | 834 | 443 |
| hint_term | 16.7 | 0.29 | 11 | 288 | 190 | 250 | 87 |
| uh_to_ul | 398.4 | 6.83 | 270 | 1281 | 1152 | 1122 | 920 |
| to_mem | 594.0 | 10.19 | 592 | 1047 | 674 | 683 | 495 |
| to_mem.MaxSize=3.Atomics=0.Hints=0 | 270.4 | 4.64 | 380 | 392 | 275 | 249 | 76 |
| to_axi | 301.6 | 5.17 | 342 | 534 | 487 | 468 | 404 |
| to_axi.MaxSize=3.Atomics=0.Hints=0.AtomicSize=0 | 262.0 | 4.49 | 307 | 503 | 456 | 432 | 385 |
| from_axi | 991.7 | 17.00 | 1298 | 1114 | 681 | 728 | 293 |
| from_axi.MaxSize=3.RdBufBeats=4.Atomics=0 | 350.6 | 6.01 | 427 | 904 | 688 | 508 | 291 |
| downsizer.MstDataWidth=4 | 144.6 | 2.48 | 185 | 229 | 209 | 226 | 178 |
| upsizer.MstDataWidth=16 | 261.9 | 4.49 | 307 | 278 | 259 | 345 | 332 |
| width_conv.MstDataWidth=4 | 144.6 | 2.48 | 185 | 229 | 209 | 226 | 178 |
| example_soc | 4301.0 | 73.75 | 4942 | 1635 | 1521 | 1646 | 1505 |

- The longest paths are in `tl_atomics`: from the held atomic (`req_q`) through the 64-bit add or
  compare to `mst_req_o.a.data`, with no flop after it. ABC maps that add as a long carry chain.
  `tl_uh_to_ul` and `tl_to_mem` on a link with atomics hold one.
- `tl_atomics` grows with the largest atomic, not the bus: on a 64-byte bus, atomics of at most 8
  bytes (`AtomicSize = 3`) take 30% of the area and a fifth of the flops of whole-word atomics.
- In `tl_demux`, `tl_mux` and `tl_xbar`, the worst paths run from a `tl_burst_lock` counter through
  the arbiter to the next count.
- In `example_soc`, the worst paths are on the scratchpad's path: from the DMA's `tl_cdc` or a
  master's port through the crossbar into `tl_fragmenter`, and from the atomic `tl_atomics` holds
  through its ALU to the scratchpad port.
- Area grows linearly in `NumPorts` for `tl_demux` and `tl_mux`, in `NumIds` for
  `tl_source_remap`, and with the square of the ports for `tl_xbar`.
