// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Static checks on link configs.

`ifndef TILELINK_ASSERTIONS_SVH
`define TILELINK_ASSERTIONS_SVH

`include "chlotzli/assertions.svh"

// Stops elaboration unless the link `__link` may drive a port built for `__port`
// (`tl_pkg::tl_cfg_fits`): the same widths, and no larger message, atomic or hint than the port
// takes. For a slave or bridge whose config is not derived from the link's. `__name` must be unique
// in the module.
`define TL_ASSERT_FITS(__name, __link, __port)                    \
  `CHL_STATIC_ASSERT(__name, tl_pkg::tl_cfg_fits(__link, __port), \
                     "the link sends what the port does not take, or their widths differ")

`endif // TILELINK_ASSERTIONS_SVH
