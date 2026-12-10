// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Shared by the proof harnesses: the link they drive and the width of `tl_fv_in_order`'s counters.

package tl_fv_pkg;

  /// The link of the harnesses: a `data_width`-byte bus, 6-bit addresses and `2**mst_width`
  /// sources. TL-UH with atomics, hints and bursts up to 4 beats, or TL-UL.
  function automatic tl_pkg::tl_cfg_t fv_cfg(
    input bit          bursts,
    input int unsigned mst_width,
    input int unsigned data_width
  );
    return bursts ? tl_pkg::tl_uh_cfg(.data_width(data_width), .max_size($clog2(data_width) + 2),
                                      .addr_width(6), .mst_width(mst_width)) :
           tl_pkg::tl_ul_cfg(.data_width(data_width), .addr_width(6), .mst_width(mst_width));
  endfunction

  /// Width of a beat counter of `tl_fv_in_order`: it counts modulo more than `capacity`.
  function automatic int unsigned seq_width(input int unsigned capacity);
    return $clog2(capacity + 1) + 1;
  endfunction

endpackage
