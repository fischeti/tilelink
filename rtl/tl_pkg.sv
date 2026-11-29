// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

package tl_pkg;

  /// TileLink conformance level. A link's level follows from its config: see `tl_level`.
  typedef enum logic [1:0] {
    UL, // Uncached Lightweight (single beat)
    UH, // Uncached Heavyweight (bursts, atomics, hints)
    C   // Cached (coherence; out of scope for now)
  } tl_level_e;

  /// Config of one link. Build it with `tl_ul_cfg` or `tl_uh_cfg`; a module's `tl_<module>_cfg`
  /// gives the link on its manager port.
  ///
  /// The shape fields set the struct types. The contract fields say what the master may send;
  /// they never change the types, only checks and unused logic.
  typedef struct packed {
    /// Shape. `w`: Width of the data bus in **bytes**. Must be a power of two.
    int unsigned DataWidth;
    /// Shape. `a`: Width of each address field in bits.
    int unsigned AddrWidth;
    /// Shape. `z`: Width of each size field in bits.
    int unsigned SizeWidth;
    /// Shape. `o`: Number of bits needed to disambiguate per-link master sources.
    int unsigned MstWidth;
    /// Shape. `i`: Number of bits needed to disambiguate per-link slave sinks.
    int unsigned SlvWidth;
    /// Contract. Largest message on the link, log2 of its bytes. At least `log2(DataWidth)`, where
    /// every message is one beat, and at most `2**SizeWidth - 1`.
    int unsigned MaxSize;
    /// Contract. The master may send `ArithmeticData` and `LogicalData`.
    bit          Atomics;
    /// Contract. Largest atomic, log2 of its bytes. At most `MaxSize`; 0 on a link without atomics.
    int unsigned AtomicSize;
    /// Contract. The master may send `Intent`.
    bit          Hints;
  } tl_cfg_t;

  /// Channel A opcodes (TL-UL and TL-UH).
  typedef enum logic [2:0] {
    PutFullData    = 3'd0,
    PutPartialData = 3'd1,
    ArithmeticData = 3'd2,
    Get            = 3'd4,
    LogicalData    = 3'd3,
    Intent         = 3'd5
  } a_opcode_e;

  /// Channel D opcodes (TL-UL and TL-UH).
  typedef enum logic [2:0] {
    AccessAck     = 3'd0,
    AccessAckData = 3'd1,
    HintAck       = 3'd2
  } d_opcode_e;

  /// `a_param` of `ArithmeticData` (§8.2.1).
  typedef enum logic [2:0] {
    ArithMin  = 3'd0, // signed minimum
    ArithMax  = 3'd1, // signed maximum
    ArithMinU = 3'd2, // unsigned minimum
    ArithMaxU = 3'd3, // unsigned maximum
    ArithAdd  = 3'd4
  } arith_param_e;

  /// `a_param` of `LogicalData` (§8.2.2).
  typedef enum logic [2:0] {
    LogicXor  = 3'd0,
    LogicOr   = 3'd1,
    LogicAnd  = 3'd2,
    LogicSwap = 3'd3
  } logic_param_e;

  /// True if the A-channel opcode is an atomic.
  function automatic logic a_opcode_is_atomic(a_opcode_e op);
    return (op == ArithmeticData) || (op == LogicalData);
  endfunction

  /// True if the A-channel opcode carries a data payload.
  function automatic logic a_opcode_has_data(a_opcode_e op);
    return (op == PutFullData) ||
           (op == PutPartialData) ||
           (op == ArithmeticData) ||
           (op == LogicalData);
  endfunction

  /// True if the D-channel opcode carries a data payload.
  function automatic logic d_opcode_has_data(d_opcode_e op);
    return (op == AccessAckData);
  endfunction

  /// The D opcode that answers a given A opcode.
  function automatic d_opcode_e a_to_d_opcode(a_opcode_e op);
    case (op)
      Get, ArithmeticData, LogicalData: return AccessAckData;
      PutFullData, PutPartialData: return AccessAck;
      Intent: return HintAck;
      default: return AccessAck;
    endcase
  endfunction

  /// True if the master may send the A-channel opcode on a `cfg` link.
  function automatic logic a_opcode_legal(a_opcode_e op, tl_cfg_t cfg);
    case (op)
      Get, PutFullData, PutPartialData: return 1'b1;
      ArithmeticData, LogicalData: return cfg.Atomics;
      Intent: return cfg.Hints;
      default: return 1'b0; // illegal encoding
    endcase
  endfunction

  /// Config of the manager port of a `tl_mux` with `num_ports` inputs: the source gets the port
  /// index as extra upper bits.
  function automatic tl_cfg_t tl_mux_cfg(input tl_cfg_t cfg, input int unsigned num_ports);
    tl_cfg_t c = cfg;
    c.MstWidth = cfg.MstWidth + $clog2(num_ports);
    return c;
  endfunction

  /// Config of the manager port of a `tl_source_remap` with `num_ids` IDs.
  function automatic tl_cfg_t tl_source_remap_cfg(input tl_cfg_t cfg, input int unsigned num_ids);
    tl_cfg_t c = cfg;
    c.MstWidth = (num_ids > 1) ? $clog2(num_ids) : 1;
    return c;
  endfunction

  /// Smallest size field that holds `max_size`.
  function automatic int unsigned tl_size_width(input int unsigned max_size);
    return (max_size > 0) ? $clog2(max_size + 1) : 1;
  endfunction

  /// TL-UL config: every message is one beat, no atomics, no hints. `size_width` 0 is the
  /// smallest that fits.
  function automatic tl_cfg_t tl_ul_cfg(
    input int unsigned data_width,
    input int unsigned addr_width = 32,
    input int unsigned mst_width  = 1,
    input int unsigned slv_width  = 1,
    input int unsigned size_width = 0
  );
    tl_cfg_t c;
    c.DataWidth  = data_width;
    c.AddrWidth  = addr_width;
    c.MaxSize    = $clog2(data_width);
    c.SizeWidth  = (size_width != 0) ? size_width : tl_size_width(c.MaxSize);
    c.MstWidth   = mst_width;
    c.SlvWidth   = slv_width;
    c.Atomics    = 1'b0;
    c.AtomicSize = 0;
    c.Hints      = 1'b0;
    return c;
  endfunction

  /// TL-UH config: messages up to `max_size` (log2 bytes), atomics and hints. `size_width` 0 is
  /// the smallest that fits. Clear `atomics` or `hints` for a master that never sends them.
  /// `atomic_size` is the largest atomic, log2 bytes; -1 is `max_size`.
  function automatic tl_cfg_t tl_uh_cfg(
    input int unsigned data_width,
    input int unsigned max_size,
    input int unsigned addr_width  = 32,
    input int unsigned mst_width   = 1,
    input int unsigned slv_width   = 1,
    input int unsigned size_width  = 0,
    input bit          atomics     = 1'b1,
    input bit          hints       = 1'b1,
    input int          atomic_size = -1
  );
    tl_cfg_t c;
    c.DataWidth  = data_width;
    c.AddrWidth  = addr_width;
    c.MaxSize    = max_size;
    c.SizeWidth  = (size_width != 0) ? size_width : tl_size_width(max_size);
    c.MstWidth   = mst_width;
    c.SlvWidth   = slv_width;
    c.Atomics    = atomics;
    c.AtomicSize = !atomics ? 0 : (atomic_size < 0) ? max_size : atomic_size;
    c.Hints      = hints;
    return c;
  endfunction

  /// True if `cfg` is consistent: a power-of-two data width, `MaxSize` at least a bus word and
  /// encodable in `SizeWidth`, and no atomic larger than `MaxSize`.
  function automatic bit tl_cfg_valid(input tl_cfg_t cfg);
    int unsigned lg_bus = $clog2(cfg.DataWidth);
    if ((cfg.DataWidth == 0) || ((1 << lg_bus) != cfg.DataWidth)) return 0;
    return (cfg.MaxSize >= lg_bus) &&
           (cfg.MaxSize <= 2 ** cfg.SizeWidth - 1) &&
           (cfg.AtomicSize <= cfg.MaxSize);
  endfunction

  /// True if a `link` may drive a port built for `port`: the same shape, and the link's master
  /// sends nothing the port does not take.
  function automatic bit tl_cfg_fits(input tl_cfg_t link, input tl_cfg_t port);
    if ((link.DataWidth != port.DataWidth) ||
        (link.AddrWidth != port.AddrWidth) ||
        (link.SizeWidth != port.SizeWidth) ||
        (link.MstWidth != port.MstWidth) ||
        (link.SlvWidth != port.SlvWidth)) begin
      return 0;
    end
    return (link.MaxSize <= port.MaxSize) &&
           (link.Atomics <= port.Atomics) &&
           (!link.Atomics || (link.AtomicSize <= port.AtomicSize)) &&
           (link.Hints <= port.Hints);
  endfunction

  /// Default config, so modules elaborate standalone (e.g. in a language server). Always override it.
  localparam tl_cfg_t TlDefaultCfg = tl_uh_cfg(.data_width(4), .max_size(7));

  /// True if a message on the link can take more than one beat.
  function automatic bit tl_has_bursts(input tl_cfg_t cfg);
    return cfg.MaxSize > $clog2(cfg.DataWidth);
  endfunction

  /// Conformance level of a link: TL-UL if it has no bursts, atomics or hints.
  function automatic tl_level_e tl_level(input tl_cfg_t cfg);
    return (tl_has_bursts(cfg) || cfg.Atomics || cfg.Hints) ? UH : UL;
  endfunction

  /// Config of the manager port of a `tl_fragmenter` that splits messages to at most `max_size`
  /// (log2 bytes). It denies larger atomics.
  function automatic tl_cfg_t tl_fragmenter_cfg(input tl_cfg_t cfg, input int unsigned max_size);
    tl_cfg_t c = cfg;
    c.MaxSize = max_size;
    if (c.AtomicSize > max_size) c.AtomicSize = max_size;
    return c;
  endfunction

  /// Config of the manager port of a `tl_atomics`: no atomics.
  function automatic tl_cfg_t tl_atomics_cfg(input tl_cfg_t cfg);
    tl_cfg_t c = cfg;
    c.Atomics    = 1'b0;
    c.AtomicSize = 0;
    return c;
  endfunction

  /// Config of the manager port of a `tl_hint_term`: no hints.
  function automatic tl_cfg_t tl_hint_term_cfg(input tl_cfg_t cfg);
    tl_cfg_t c = cfg;
    c.Hints = 1'b0;
    return c;
  endfunction

  /// Config of the manager port of a `tl_uh_to_ul`: the same widths, one beat per message, no
  /// atomics, no hints.
  function automatic tl_cfg_t tl_uh_to_ul_cfg(input tl_cfg_t cfg);
    return tl_atomics_cfg(tl_fragmenter_cfg(tl_hint_term_cfg(cfg), $clog2(cfg.DataWidth)));
  endfunction

  /// Config of the manager port of a `tl_downsizer` to a `data_width`-byte bus. Messages stay the
  /// same, so one larger than the narrow bus becomes a burst.
  function automatic tl_cfg_t tl_downsizer_cfg(input tl_cfg_t cfg, input int unsigned data_width);
    tl_cfg_t c = cfg;
    c.DataWidth = data_width;
    return c;
  endfunction

  /// Config of the manager port of a `tl_upsizer` to a `data_width`-byte bus. `MaxSize` is at
  /// least the wider bus word, and `SizeWidth` grows with it if needed.
  function automatic tl_cfg_t tl_upsizer_cfg(input tl_cfg_t cfg, input int unsigned data_width);
    tl_cfg_t c = cfg;
    c.DataWidth = data_width;
    if (c.MaxSize < $clog2(data_width)) c.MaxSize = $clog2(data_width);
    if (c.MaxSize > 2 ** c.SizeWidth - 1) c.SizeWidth = tl_size_width(c.MaxSize);
    return c;
  endfunction

  /// Config of the manager port of a `tl_width_conv` to a `data_width`-byte bus: that of the
  /// `tl_downsizer` or `tl_upsizer` it uses. Equal widths keep `cfg`.
  function automatic tl_cfg_t tl_width_conv_cfg(input tl_cfg_t cfg, input int unsigned data_width);
    return (data_width < cfg.DataWidth) ? tl_downsizer_cfg(cfg, data_width) :
           tl_upsizer_cfg(cfg, data_width);
  endfunction

  /// Width of a counter that holds the beats of the largest message minus one. At least 1.
  function automatic int unsigned tl_beat_cnt_width(input tl_cfg_t cfg);
    int unsigned lg_bytes = $clog2(cfg.DataWidth);
    return (cfg.MaxSize > lg_bytes) ? (cfg.MaxSize - lg_bytes) : 1;
  endfunction

  /// Number of beats of a message on a `bus_bytes`-wide bus. Messages without data are one beat.
  /// Synthesizable when `bus_bytes` is a constant power of two.
  function automatic int unsigned tl_num_beats(
    input logic        has_data,
    input int unsigned size, // log2(bytes)
    input int unsigned bus_bytes
  );
    int unsigned lg_bus = $clog2(bus_bytes);
    if (!has_data || (size <= lg_bus)) return 1;
    return 1 << (size - lg_bus);
  endfunction

  /// `tl_num_beats` for RTL on a `cfg` link: sizes above `MaxSize` count as `MaxSize`, so the
  /// result fits `tl_beat_cnt_width`, and on a link without bursts it is the constant 1.
  function automatic int unsigned tl_msg_beats(
    input tl_cfg_t     cfg,
    input logic        has_data,
    input int unsigned size // log2(bytes)
  );
    if (!tl_has_bursts(cfg)) return 1;
    return tl_num_beats(has_data, (size > cfg.MaxSize) ? cfg.MaxSize : size, cfg.DataWidth);
  endfunction

endpackage
