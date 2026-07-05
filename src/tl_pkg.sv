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

  /// Operation code. Identifies the type of message carried by the channel.
  typedef logic [2:0] a_code_t;

endpackage
