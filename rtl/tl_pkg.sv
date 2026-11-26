package tl_pkg;

  typedef struct packed {
    /// `w`: Width of the data bus in **bytes**. Must be a power of two.
    int unsigned DataWidth;
    /// `a`: Width of each address field in bits.
    int unsigned AddrWidth;
    /// `z`: Width of each size field in bits.
    int unsigned SizeWidth;
    /// `o`: Number of bits needed to disambiguate per-link master sources.
    int unsigned MstWidth;
    /// `i`: Number of bits needed to disambiguate per-link slave sinks.
    int unsigned SlvWidth;
  } tl_cfg_t;

  /// Default config, so modules elaborate standalone (e.g. in a language server). Always override it.
  localparam tl_cfg_t TlDefaultCfg = '{
      DataWidth: 4, // 4-byte (32-bit) data bus
      AddrWidth: 32,
      SizeWidth: 3,
      MstWidth:  1,
      SlvWidth:  1
  };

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

  /// TileLink conformance level.
  typedef enum logic [1:0] {
    UL, // Uncached Lightweight (single beat)
    UH, // Uncached Heavyweight (bursts, atomics, hints)
    C   // Cached (coherence; out of scope for now)
  } tl_level_e;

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

  /// True if an A-channel opcode is legal at the given conformance level.
  function automatic logic a_opcode_legal(a_opcode_e op, tl_level_e level);
    case (op)
      Get, PutFullData, PutPartialData: return 1'b1; // TL-UL and up
      ArithmeticData, LogicalData, Intent: return (level != UL); // TL-UH and up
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

  /// Width of a counter that holds the beats of the largest burst (`2**(2**SizeWidth - 1)` bytes)
  /// minus one.
  function automatic int unsigned tl_beat_cnt_width(input tl_cfg_t cfg);
    int unsigned max_size = 2 ** cfg.SizeWidth - 1;
    int unsigned lg_bytes = $clog2(cfg.DataWidth);
    return (max_size > lg_bytes) ? (max_size - lg_bytes) : 1;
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

endpackage
