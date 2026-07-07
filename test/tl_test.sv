// TileLink DV package (Layer 1). Native SystemVerilog — no UVM, no cocotb — so the components are
// reusable across simulators. Confirmed to run on Verilator 5.050 with `--binary --timing --assert`.
//
// Contents:
//   * `tl_a_beat` / `tl_d_beat` : plain transaction data classes (no `rand`, no signal handles).
//   * `tl_driver`               : low-level pin wiggler over a `virtual TileLink` interface. One
//                                 class serves both sides — master tasks (`send_a`/`recv_d`) and
//                                 slave tasks (`recv_a`/`send_d`) touch disjoint signals, so a master
//                                 and a slave agent may share the same bus.
//   * `tl_rand_master`          : issues legal random A messages, hand-rolled with `$urandom_range`
//                                 (portable to every simulator, per the DV plan), then drains the
//                                 matching D response. Single-outstanding, so sources never collide.
//   * `tl_rand_slave`           : accepts A, returns protocol-correct D (echoes opcode/size/source,
//                                 random data, random `denied`), with random ready back-pressure.
//
// Legality is generated up-front here so a `bind`-ed `tl_assert` stays silent on this traffic; the
// checker remains the source of truth for what "legal" means.

`include "tilelink/typedef.svh"

package tl_test;

  import tl_pkg::*;

  // ------------------------------------------------------------------------------------------------
  // Transactions
  // ------------------------------------------------------------------------------------------------

  /// One beat on the A channel. Field names drop the `a_` prefix; the driver maps them to the flat
  /// interface signals (`opcode` -> `a_opcode`, ...).
  class tl_a_beat #(
    parameter tl_cfg_t cfg = TlDefaultCfg
  );
    `TL_TYPEDEF_FIELDS_ANON_T(cfg)
    a_opcode_e  opcode  = Get;
    logic [2:0] param   = '0;
    size_t      size    = '0;
    source_t    source  = '0;
    addr_t      address = '0;
    mask_t      mask    = '0;
    data_t      data    = '0;
    logic       corrupt = '0;
  endclass

  /// One beat on the D channel.
  class tl_d_beat #(
    parameter tl_cfg_t cfg = TlDefaultCfg
  );
    `TL_TYPEDEF_FIELDS_ANON_T(cfg)
    d_opcode_e  opcode  = AccessAck;
    logic [1:0] param   = '0;
    size_t      size    = '0;
    source_t    source  = '0;
    sink_t      sink    = '0;
    logic       denied  = '0;
    data_t      data    = '0;
    logic       corrupt = '0;
  endclass

  // ------------------------------------------------------------------------------------------------
  // Low-level driver
  // ------------------------------------------------------------------------------------------------

  /// Drives/samples a single `TileLink` interface. `TA` is the stimulus application delay after the
  /// clock edge, `TT` the sampling (test) time within the cycle — the AXI_BUS_DV timing idiom.
  class tl_driver #(
    parameter tl_cfg_t cfg = TlDefaultCfg,
    parameter time     TA  = 0ns,
    parameter time     TT  = 0ns
  );
    typedef tl_a_beat #(.cfg(cfg)) a_beat_t;
    typedef tl_d_beat #(.cfg(cfg)) d_beat_t;

    virtual TileLink #(.cfg(cfg)) tl;

    function new(virtual TileLink #(.cfg(cfg)) tl);
      this.tl = tl;
    endfunction

    /// Idle everything the master owns (A payload + a_valid + d_ready).
    function void reset_master();
      tl.a_opcode  <= Get;
      tl.a_param   <= '0;
      tl.a_size    <= '0;
      tl.a_source  <= '0;
      tl.a_address <= '0;
      tl.a_mask    <= '0;
      tl.a_data    <= '0;
      tl.a_corrupt <= '0;
      tl.a_valid   <= 1'b0;
      tl.d_ready   <= 1'b0;
    endfunction

    /// Idle everything the slave owns (D payload + d_valid + a_ready).
    function void reset_slave();
      tl.a_ready   <= 1'b0;
      tl.d_opcode  <= AccessAck;
      tl.d_param   <= '0;
      tl.d_size    <= '0;
      tl.d_source  <= '0;
      tl.d_sink    <= '0;
      tl.d_denied  <= '0;
      tl.d_data    <= '0;
      tl.d_corrupt <= '0;
      tl.d_valid   <= 1'b0;
    endfunction

    task cycle_start; #TT; endtask
    task cycle_end;   @(posedge tl.clk_i); endtask

    /// Master: present one A beat, block until it is accepted.
    task send_a(input a_beat_t b);
      tl.a_opcode  <= #TA b.opcode;
      tl.a_param   <= #TA b.param;
      tl.a_size    <= #TA b.size;
      tl.a_source  <= #TA b.source;
      tl.a_address <= #TA b.address;
      tl.a_mask    <= #TA b.mask;
      tl.a_data    <= #TA b.data;
      tl.a_corrupt <= #TA b.corrupt;
      tl.a_valid   <= #TA 1'b1;
      cycle_start();
      while (tl.a_ready != 1'b1) begin cycle_end(); cycle_start(); end
      cycle_end();
      tl.a_opcode  <= #TA Get;
      tl.a_param   <= #TA '0;
      tl.a_size    <= #TA '0;
      tl.a_source  <= #TA '0;
      tl.a_address <= #TA '0;
      tl.a_mask    <= #TA '0;
      tl.a_data    <= #TA '0;
      tl.a_corrupt <= #TA '0;
      tl.a_valid   <= #TA 1'b0;
    endtask

    /// Slave: assert a_ready and capture one A beat.
    task recv_a(output a_beat_t b);
      tl.a_ready <= #TA 1'b1;
      cycle_start();
      while (tl.a_valid != 1'b1) begin cycle_end(); cycle_start(); end
      b = new;
      b.opcode  = tl.a_opcode;
      b.param   = tl.a_param;
      b.size    = tl.a_size;
      b.source  = tl.a_source;
      b.address = tl.a_address;
      b.mask    = tl.a_mask;
      b.data    = tl.a_data;
      b.corrupt = tl.a_corrupt;
      cycle_end();
      tl.a_ready <= #TA 1'b0;
    endtask

    /// Slave: present one D beat, block until it is accepted.
    task send_d(input d_beat_t b);
      tl.d_opcode  <= #TA b.opcode;
      tl.d_param   <= #TA b.param;
      tl.d_size    <= #TA b.size;
      tl.d_source  <= #TA b.source;
      tl.d_sink    <= #TA b.sink;
      tl.d_denied  <= #TA b.denied;
      tl.d_data    <= #TA b.data;
      tl.d_corrupt <= #TA b.corrupt;
      tl.d_valid   <= #TA 1'b1;
      cycle_start();
      while (tl.d_ready != 1'b1) begin cycle_end(); cycle_start(); end
      cycle_end();
      tl.d_opcode  <= #TA AccessAck;
      tl.d_param   <= #TA '0;
      tl.d_size    <= #TA '0;
      tl.d_source  <= #TA '0;
      tl.d_sink    <= #TA '0;
      tl.d_denied  <= #TA '0;
      tl.d_data    <= #TA '0;
      tl.d_corrupt <= #TA '0;
      tl.d_valid   <= #TA 1'b0;
    endtask

    /// Master: assert d_ready and capture one D beat.
    task recv_d(output d_beat_t b);
      tl.d_ready <= #TA 1'b1;
      cycle_start();
      while (tl.d_valid != 1'b1) begin cycle_end(); cycle_start(); end
      b = new;
      b.opcode  = tl.d_opcode;
      b.param   = tl.d_param;
      b.size    = tl.d_size;
      b.source  = tl.d_source;
      b.sink    = tl.d_sink;
      b.denied  = tl.d_denied;
      b.data    = tl.d_data;
      b.corrupt = tl.d_corrupt;
      cycle_end();
      tl.d_ready <= #TA 1'b0;
    endtask

    /// Passive: capture the next accepted A beat (for a monitor/scoreboard).
    task mon_a(output a_beat_t b);
      cycle_start();
      while (!(tl.a_valid && tl.a_ready)) begin cycle_end(); cycle_start(); end
      b = new;
      b.opcode  = tl.a_opcode;
      b.param   = tl.a_param;
      b.size    = tl.a_size;
      b.source  = tl.a_source;
      b.address = tl.a_address;
      b.mask    = tl.a_mask;
      b.data    = tl.a_data;
      b.corrupt = tl.a_corrupt;
      cycle_end();
    endtask

    /// Passive: capture the next accepted D beat (for a monitor/scoreboard).
    task mon_d(output d_beat_t b);
      cycle_start();
      while (!(tl.d_valid && tl.d_ready)) begin cycle_end(); cycle_start(); end
      b = new;
      b.opcode  = tl.d_opcode;
      b.param   = tl.d_param;
      b.size    = tl.d_size;
      b.source  = tl.d_source;
      b.sink    = tl.d_sink;
      b.denied  = tl.d_denied;
      b.data    = tl.d_data;
      b.corrupt = tl.d_corrupt;
      cycle_end();
    endtask
  endclass

  // ------------------------------------------------------------------------------------------------
  // Random master
  // ------------------------------------------------------------------------------------------------

  /// Issues legal random A messages for the configured conformance level and drains their responses.
  /// Blocking / single-outstanding: it fully consumes one message's D response before the next A, so
  /// a source is never reused while outstanding.
  class tl_rand_master #(
    parameter tl_cfg_t     cfg           = TlDefaultCfg,
    parameter tl_level_e   Level         = UH,
    parameter time         TA            = 0ns,
    parameter time         TT            = 0ns,
    parameter int unsigned MaxBurstBeats = 4,
    parameter int unsigned CorruptPct    = 0   // chance a data-bearing A beat sets `corrupt`
  );
    localparam int unsigned DataBytes = cfg.DataWidth;
    localparam int unsigned SrcW      = cfg.MstWidth;
    localparam int unsigned BusLog2   = $clog2(DataBytes);
    localparam int unsigned MaxSizeUH = BusLog2 + $clog2(MaxBurstBeats);

    // Field types (addr_t, size_t, source_t, sink_t, mask_t, data_t) from the shared width macros.
    `TL_TYPEDEF_FIELDS_ANON_T(cfg)

    typedef tl_a_beat #(.cfg(cfg)) a_beat_t;
    typedef tl_d_beat #(.cfg(cfg)) d_beat_t;
    typedef tl_driver #(.cfg(cfg), .TA(TA), .TT(TT)) drv_t;

    drv_t drv;

    function new(virtual TileLink #(.cfg(cfg)) tl);
      drv = new(tl);
    endfunction

    function void reset();
      drv.reset_master();
    endfunction

    /// Natural contiguous byte-lane mask for a naturally aligned access (spec Sec 4.5).
    function automatic mask_t nat_mask(size_t size, addr_t addr);
      mask_t       m   = '0;
      int unsigned n   = 1 << size;
      int unsigned off = addr % DataBytes;
      for (int unsigned b = 0; b < DataBytes; b++)
        if (b >= off && b < off + n) m[b] = 1'b1;
      return m;
    endfunction

    /// Build one legal A message descriptor (data varies per beat inside `send_msg`).
    function automatic a_beat_t rand_a_beat();
      a_beat_t     b = new;
      a_opcode_e   op;
      int unsigned max_size;
      size_t       size;
      // Pick a legal opcode for the level.
      if (Level == UL) begin
        case ($urandom_range(0, 2))
          0:       op = Get;
          1:       op = PutFullData;
          default: op = PutPartialData;
        endcase
      end else begin
        case ($urandom_range(0, 5))
          0:       op = Get;
          1:       op = PutFullData;
          2:       op = PutPartialData;
          3:       op = ArithmeticData;
          4:       op = LogicalData;
          default: op = Intent;
        endcase
      end
      // TL-UL is single-beat; TL-UH may burst up to MaxBurstBeats.
      max_size = (Level == UL) ? BusLog2 : MaxSizeUH;
      size     = size_t'($urandom_range(0, max_size));

      b.opcode  = op;
      b.param   = '0;
      b.size    = size;
      b.source  = source_t'($urandom_range(0, (2**SrcW) - 1));
      b.address = addr_t'($urandom) & ~((addr_t'(1) << size) - 1);  // aligned to 2**size, any offset below
      b.mask    = (op == PutPartialData) ? (nat_mask(size, b.address) & mask_t'($urandom))
                                         : nat_mask(size, b.address);
      b.data    = $urandom;
      // Optionally corrupt a data-bearing beat (roll in [1,100] so the 0% default is a clean miss).
      b.corrupt = a_opcode_has_data(op) && ($urandom_range(1, 100) <= CorruptPct);
      return b;
    endfunction

    /// Drive one full A message and drain its D response.
    task automatic send_msg(input a_beat_t b);
      int unsigned a_nb = tl_num_beats(a_opcode_has_data(b.opcode), 32'(b.size), DataBytes);
      d_opcode_e   dop  = a_to_d_opcode(b.opcode);
      int unsigned d_nb = tl_num_beats(d_opcode_has_data(dop), 32'(b.size), DataBytes);
      for (int unsigned i = 0; i < a_nb; i++) begin
        a_beat_t bb = new;
        bb.opcode  = b.opcode;
        bb.param   = b.param;
        bb.size    = b.size;
        bb.source  = b.source;
        bb.address = b.address;
        bb.mask    = b.mask;
        bb.corrupt = b.corrupt;
        bb.data    = b.data + i;  // vary data per beat; control stays constant (a_burst_const)
        drv.send_a(bb);
      end
      for (int unsigned i = 0; i < d_nb; i++) begin
        d_beat_t db;
        drv.recv_d(db);
      end
    endtask

    /// Run `n_txn` random messages, with occasional idle gaps between them.
    task automatic run(input int unsigned n_txn);
      for (int unsigned i = 0; i < n_txn; i++) begin
        a_beat_t b = rand_a_beat();
        repeat ($urandom_range(0, 2)) drv.cycle_end();  // idle: a_valid stays low
        send_msg(b);
      end
    endtask

    /// Directed helper: send exactly this beat (e.g. an illegal one for a negative test).
    task automatic send_directed(input a_beat_t b);
      send_msg(b);
    endtask
  endclass

  // ------------------------------------------------------------------------------------------------
  // Random slave
  // ------------------------------------------------------------------------------------------------

  /// Accepts A messages and returns protocol-correct D responses. One message at a time.
  class tl_rand_slave #(
    parameter tl_cfg_t     cfg        = TlDefaultCfg,
    parameter time         TA         = 0ns,
    parameter time         TT         = 0ns,
    parameter int unsigned DeniedPct  = 10,  // chance a response is `denied`
    parameter int unsigned MaxStall   = 3    // max random ready/response back-pressure, in cycles
  );
    localparam int unsigned DataBytes = cfg.DataWidth;

    typedef tl_a_beat #(.cfg(cfg)) a_beat_t;
    typedef tl_d_beat #(.cfg(cfg)) d_beat_t;
    typedef tl_driver #(.cfg(cfg), .TA(TA), .TT(TT)) drv_t;

    drv_t drv;

    function new(virtual TileLink #(.cfg(cfg)) tl);
      drv = new(tl);
    endfunction

    function void reset();
      drv.reset_slave();
    endfunction

    /// Serve requests forever.
    task automatic run();
      forever begin
        a_beat_t     ab;
        d_opcode_e   dop;
        int unsigned a_nb, d_nb;
        logic        deny;

        repeat ($urandom_range(0, MaxStall)) drv.cycle_end();  // A back-pressure: a_ready stays low
        drv.recv_a(ab);
        a_nb = tl_num_beats(a_opcode_has_data(ab.opcode), 32'(ab.size), DataBytes);
        for (int unsigned i = 1; i < a_nb; i++) drv.recv_a(ab);  // consume remaining request beats

        dop  = a_to_d_opcode(ab.opcode);
        d_nb = tl_num_beats(d_opcode_has_data(dop), 32'(ab.size), DataBytes);
        deny = ($urandom_range(1, 100) <= DeniedPct);  // one decision for the whole burst (d_burst_const)

        repeat ($urandom_range(0, MaxStall)) drv.cycle_end();  // response latency: d_valid stays low
        for (int unsigned i = 0; i < d_nb; i++) begin
          d_beat_t db = new;
          db.opcode  = dop;
          db.param   = '0;
          db.size    = ab.size;
          db.source  = ab.source;
          db.sink    = '0;
          db.denied  = deny;
          db.corrupt = deny && d_opcode_has_data(dop);  // denied data must be marked corrupt
          db.data    = $urandom;
          drv.send_d(db);
        end
      end
    endtask
  endclass

endpackage
