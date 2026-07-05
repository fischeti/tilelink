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

  /// Opcode for channel A, currently limited to TL-UL and TL-UH.
  typedef enum logic [2:0] {
    PutFullData    = 3'd0,
    PutPartialData = 3'd1,
    ArithmeticData = 3'd2,
    Get            = 3'd4,
    LogicalData    = 3'd3,
    Intent         = 3'd5
  } a_opcode_e;

  /// Opcode for channel D, currently limited to TL-UL and TL-UH.
  typedef enum logic [2:0] {
    AccessAck      = 3'd0,
    AccessAckData  = 3'd1,
    HintAck        = 3'd2
  } d_opcode_e;

endpackage
