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
//                                 (portable to every simulator, per the DV plan), and drains their D
//                                 responses. Up to `MaxOutstanding` messages in flight via a source-ID
//                                 pool (concurrent, out-of-order tolerant); depth 1 = single-outstanding.
//   * `tl_rand_slave`           : accepts A into a pending queue and returns protocol-correct D from a
//                                 separate thread (echoes opcode/size/source, random data, random
//                                 `denied`) — up to `MaxOutstanding` accepted, optionally answered out
//                                 of order — with random ready/response back-pressure.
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
  /// Up to `MaxOutstanding` messages may be in flight at once: a requester thread issues A messages
  /// (each drawing a distinct source from a pool that caps the depth), and a responder thread drains
  /// their D responses and frees the source. Tolerant of out-of-order D. Depth 1 = single-outstanding.
  class tl_rand_master #(
    parameter tl_cfg_t     cfg           = TlDefaultCfg,
    parameter tl_level_e   Level         = UH,
    parameter time         TA            = 0ns,
    parameter time         TT            = 0ns,
    parameter int unsigned MaxBurstBeats  = 4,
    parameter int unsigned CorruptPct     = 0,  // chance a data-bearing A beat sets `corrupt`
    parameter bit          MemOpsOnly     = 0,  // restrict to Get/PutFull/PutPartial (no atomics/hints)
    parameter int unsigned AddrSpaceBytes = 0,  // confine addresses to [0,N) (power of two, >= max
                                                // access); 0 = full address space. A small window
                                                // makes Puts and Gets collide so a golden-memory
                                                // scoreboard actually checks write-then-read-back.
    parameter int unsigned MaxOutstanding = 1   // max in-flight A messages; the source-ID pool caps
                                                // this at 2**MstWidth. 1 = single-outstanding.
  );
    // Field types (addr_t, size_t, source_t, sink_t, mask_t, data_t) from the shared width macros.
    `TL_TYPEDEF_FIELDS_ANON_T(cfg)

    typedef tl_a_beat #(.cfg(cfg)) a_beat_t;
    typedef tl_d_beat #(.cfg(cfg)) d_beat_t;
    typedef tl_driver #(.cfg(cfg), .TA(TA), .TT(TT)) drv_t;

    // Number of distinct source IDs the pool draws from = the effective outstanding cap.
    localparam int unsigned NumSrc = (MaxOutstanding < (2**cfg.MstWidth)) ? MaxOutstanding
                                                                          : (2**cfg.MstWidth);

    drv_t drv;
    // Free-list of source IDs. `get()` blocks when empty, so it both bounds the outstanding depth and
    // guarantees a source is never reused while its response is still in flight.
    mailbox #(int unsigned) free_src;

    function new(virtual TileLink #(.cfg(cfg)) tl);
      drv      = new(tl);
      free_src = new();
      init_src_pool();
    endfunction

    /// (Re)fill the source pool with IDs 0..NumSrc-1 (draining any stale entries first).
    function void init_src_pool();
      int unsigned s;
      while (free_src.try_get(s) > 0) // drain any stale entries
      for (int unsigned i = 0; i < NumSrc; i++) void'(free_src.try_put(i));  // unbounded: never fails
    endfunction

    function void reset();
      drv.reset_master();
      init_src_pool();
    endfunction

    /// Natural contiguous byte-lane mask for a naturally aligned access (spec Sec 4.5).
    function automatic mask_t nat_mask(size_t size, addr_t addr);
      mask_t       m   = '0;
      int unsigned n   = 1 << size;
      int unsigned off = addr % cfg.DataWidth;
      for (int unsigned b = 0; b < cfg.DataWidth; b++)
        if (b >= off && b < off + n) m[b] = 1'b1;
      return m;
    endfunction

    /// Build one legal A message descriptor (data varies per beat inside `send_msg`).
    function automatic a_beat_t rand_a_beat();
      a_beat_t     b = new;
      a_opcode_e   op;
      int unsigned max_size;
      size_t       size;
      // Pick a legal opcode for the level. `MemOpsOnly` and TL-UL both restrict to the three
      // memory-mapped opcodes (a golden-memory scoreboard only models Get/Put data integrity).
      if (MemOpsOnly || (Level == UL)) begin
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
      max_size = (Level == UL) ? $clog2(cfg.DataWidth) : $clog2(cfg.DataWidth) + $clog2(MaxBurstBeats);
      size     = size_t'($urandom_range(0, max_size));

      b.opcode  = op;
      b.param   = '0;
      b.size    = size;
      b.source  = '0;  // stamped by the requester thread from the source-ID pool
      // Confine to the address window (if any), then align down to 2**size.
      b.address = addr_t'($urandom);
      if (AddrSpaceBytes != 0) b.address = b.address & addr_t'(AddrSpaceBytes - 1);
      b.address = b.address & ~((addr_t'(1) << size) - 1);
      b.mask    = (op == PutPartialData) ? (nat_mask(size, b.address) & mask_t'($urandom))
                                         : nat_mask(size, b.address);
      b.data    = $urandom;
      // Optionally corrupt a data-bearing beat (roll in [1,100] so the 0% default is a clean miss).
      b.corrupt = a_opcode_has_data(op) && ($urandom_range(1, 100) <= CorruptPct);
      return b;
    endfunction

    /// Drive one full A message (all its beats). Does not touch the D channel.
    task automatic send_a_msg(input a_beat_t b);
      int unsigned a_nb = tl_num_beats(a_opcode_has_data(b.opcode), int'(b.size), cfg.DataWidth);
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
    endtask

    /// Receive one full D message (its beats are contiguous on the channel) and return its source.
    /// Derives the beat count from the first beat, so it keys on whatever source arrives and thus
    /// tolerates out-of-order responses across sources.
    task automatic recv_d_msg(output int unsigned src);
      d_beat_t     db;
      int unsigned d_nb;
      drv.recv_d(db);
      src  = int'(db.source);
      d_nb = tl_num_beats(d_opcode_has_data(db.opcode), int'(db.size), cfg.DataWidth);
      for (int unsigned i = 1; i < d_nb; i++) drv.recv_d(db);
    endtask

    /// Blocking single message: drive the A burst, then drain its D. Used by the directed helper.
    task automatic send_msg(input a_beat_t b);
      int unsigned src;
      send_a_msg(b);
      recv_d_msg(src);
    endtask

    /// Run `n_txn` random messages with up to `MaxOutstanding` in flight. A requester thread issues A
    /// messages (each drawing a free source from the pool, blocking at the depth cap); a responder
    /// thread drains their D responses and returns the source to the pool. Tolerates out-of-order D.
    task automatic run(input int unsigned n_txn);
      fork
        begin : requester
          for (int unsigned i = 0; i < n_txn; i++) begin
            int unsigned src;
            a_beat_t     b = rand_a_beat();
            repeat ($urandom_range(0, 2)) drv.cycle_end();  // idle: a_valid stays low
            free_src.get(src);                              // blocks while MaxOutstanding are in flight
            b.source = source_t'(src);
            send_a_msg(b);
          end
        end
        begin : responder
          for (int unsigned i = 0; i < n_txn; i++) begin
            int unsigned src;
            recv_d_msg(src);
            free_src.put(src);
          end
        end
      join
    endtask

    /// Directed helper: send exactly this beat (e.g. an illegal one for a negative test).
    task automatic send_directed(input a_beat_t b);
      send_msg(b);
    endtask
  endclass

  // ------------------------------------------------------------------------------------------------
  // Random slave
  // ------------------------------------------------------------------------------------------------

  /// Accepts A messages and returns protocol-correct D responses, with up to `MaxOutstanding`
  /// accepted-but-unanswered at once (a_ready back-pressure when full). Responses go out in request
  /// order by default, or in random order when `OutOfOrder` is set.
  class tl_rand_slave #(
    parameter tl_cfg_t     cfg            = TlDefaultCfg,
    parameter time         TA             = 0ns,
    parameter time         TT             = 0ns,
    parameter int unsigned DeniedPct      = 10,  // chance a response is `denied`
    parameter int unsigned MaxStall       = 3,   // max random ready/response back-pressure, in cycles
    parameter int unsigned MaxOutstanding = 1,   // accepted-but-unanswered request cap (a_ready
                                                 // back-pressure when full). 1 = single-outstanding.
    parameter bit          OutOfOrder     = 0    // 1 = answer pending requests in random order
  );

    typedef tl_a_beat #(.cfg(cfg)) a_beat_t;
    typedef tl_d_beat #(.cfg(cfg)) d_beat_t;
    typedef tl_driver #(.cfg(cfg), .TA(TA), .TT(TT)) drv_t;

    drv_t    drv;
    // Accepted requests awaiting a D response (first beat of each message carries source/size/opcode).
    a_beat_t pend_q[$];

    function new(virtual TileLink #(.cfg(cfg)) tl);
      drv = new(tl);
    endfunction

    function void reset();
      drv.reset_slave();
      pend_q.delete();
    endfunction

    /// Accept A messages into the pending queue, back-pressuring a_ready when it is full.
    task automatic accept();
      forever begin
        a_beat_t     ab;
        int unsigned a_nb;
        wait (pend_q.size() < MaxOutstanding);                  // room to accept another message
        repeat ($urandom_range(0, MaxStall)) drv.cycle_end();  // A back-pressure: a_ready stays low
        drv.recv_a(ab);
        a_nb = tl_num_beats(a_opcode_has_data(ab.opcode), int'(ab.size), cfg.DataWidth);
        for (int unsigned i = 1; i < a_nb; i++) drv.recv_a(ab);  // consume remaining request beats
        pend_q.push_back(ab);
      end
    endtask

    /// Answer pending requests with protocol-correct D bursts (in request order, or random if OoO).
    task automatic respond();
      forever begin
        a_beat_t     ab;
        d_opcode_e   dop;
        int unsigned d_nb, idx;
        logic        deny;

        wait (pend_q.size() > 0);
        idx = OutOfOrder ? $urandom_range(0, pend_q.size() - 1) : 0;
        ab  = pend_q[idx];
        pend_q.delete(idx);

        dop  = a_to_d_opcode(ab.opcode);
        d_nb = tl_num_beats(d_opcode_has_data(dop), int'(ab.size), cfg.DataWidth);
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

    /// Serve requests forever, accepting and responding concurrently (up to MaxOutstanding in flight).
    task automatic run();
      fork
        accept();
        respond();
      join
    endtask
  endclass

  endclass

endpackage
