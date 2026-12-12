// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// TileLink DV package, plain SystemVerilog (runs on Verilator 5.050).
//
//   `tl_a_beat`, `tl_d_beat` : one beat on A / D
//   `tl_driver`              : drives and samples a `virtual tl_if`, for either side of the bus
//   `tl_rand_master`         : sends legal random requests, up to `MaxOutstanding` in flight
//   `tl_rand_slave`          : answers requests, optionally out of order, with random stalls
//   `tl_monitor`             : sends every accepted A/D beat to two mailboxes
//   `tl_scoreboard`          : checks responses, matched by source, against its own memory

`include "tilelink/typedef.svh"

package tl_test_pkg;

  import tl_pkg::*;

  // ------------------------------------------------------------------------------------------------
  // Transactions
  // ------------------------------------------------------------------------------------------------

  /// One beat on the A channel.
  class tl_a_beat #(parameter tl_cfg_t Cfg = TlDefaultCfg);
    `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
    a_opcode_e  opcode = Get;
    logic [2:0] param = '0;
    size_t      size = '0;
    source_t    source = '0;
    addr_t      address = '0;
    mask_t      mask = '0;
    data_t      data = '0;
    logic       corrupt = '0;
  endclass

  /// One beat on the D channel.
  class tl_d_beat #(parameter tl_cfg_t Cfg = TlDefaultCfg);
    `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
    d_opcode_e  opcode = AccessAck;
    logic [1:0] param = '0;
    size_t      size = '0;
    source_t    source = '0;
    sink_t      sink = '0;
    logic       denied = '0;
    data_t      data = '0;
    logic       corrupt = '0;
  endclass

  // ------------------------------------------------------------------------------------------------
  // Low-level driver
  // ------------------------------------------------------------------------------------------------

  /// Drives and samples one `tl_if` interface. Outputs change `TA` after the clock edge; inputs
  /// are sampled `TT` after it.
  class tl_driver #(
    parameter tl_cfg_t Cfg = TlDefaultCfg,
    parameter time     TA  = 0ns,
    parameter time     TT  = 0ns
  );
    typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
    typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;

    virtual tl_if #(.Cfg(Cfg)) tl;

    function new(virtual tl_if #(.Cfg(Cfg)) tl);
      this.tl = tl;
    endfunction

    /// Idle the master's signals.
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

    /// Idle the slave's signals.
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

    task cycle_start;
      #TT;
    endtask
    task cycle_end;
      @(posedge tl.clk_i);
    endtask

    /// Master: send one A beat and wait until it is accepted.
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
      while (!tl.a_ready) begin
        cycle_end();
        cycle_start();
      end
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

    /// Slave: receive one A beat.
    task recv_a(output a_beat_t b);
      tl.a_ready <= #TA 1'b1;
      cycle_start();
      while (!tl.a_valid) begin
        cycle_end();
        cycle_start();
      end
      b         = new;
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

    /// Slave: send one D beat and wait until it is accepted.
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
      while (!tl.d_ready) begin
        cycle_end();
        cycle_start();
      end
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

    /// Master: receive one D beat.
    task recv_d(output d_beat_t b);
      tl.d_ready <= #TA 1'b1;
      cycle_start();
      while (!tl.d_valid) begin
        cycle_end();
        cycle_start();
      end
      b         = new;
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

    /// Passive: wait for the next accepted A beat.
    task mon_a(output a_beat_t b);
      cycle_start();
      while (!(tl.a_valid && tl.a_ready)) begin
        cycle_end();
        cycle_start();
      end
      b         = new;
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

    /// Passive: wait for the next accepted D beat.
    task mon_d(output d_beat_t b);
      cycle_start();
      while (!(tl.d_valid && tl.d_ready)) begin
        cycle_end();
        cycle_start();
      end
      b         = new;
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

  /// Sends legal random requests and receives their responses, in any order. Each request takes a
  /// free source ID; the number of IDs limits how many are in flight.
  class tl_rand_master #(
    parameter tl_cfg_t     Cfg            = TlDefaultCfg,
    parameter time         TA             = 0ns,
    parameter time         TT             = 0ns,
    parameter int unsigned MaxBurstBeats  = 4,
    parameter int unsigned CorruptPct     = 0, // % of data beats with `corrupt` set
    parameter bit          MemOpsOnly     = 0, // only Get / PutFullData / PutPartialData
    parameter int unsigned AddrSpaceBytes = 0, // keep addresses below N (power of two); 0 = no limit.
                                               // A small range makes reads hit earlier writes.
    parameter longint unsigned AddrBase       = 0, // with AddrSpaceBytes: addresses in [base, base + N),
                                                   // base a multiple of N
    parameter int unsigned     MaxOutstanding = 1, // max requests in flight, at most 2**MstWidth
    // No two requests in flight touch the same bytes. Responses from different sources are not
    // ordered, so a scoreboard can only predict reads that no in-flight write overlaps.
    parameter bit          NoAddrOverlap = 0,
    parameter int unsigned MaxDStall     = 0, // max random cycles with `d_ready` low before each D beat
    parameter int unsigned MaxAStall     = 0 // max random cycles with `a_valid` low inside a burst
  );
    `TL_TYPEDEF_FIELDS_ANON_T(Cfg)

    typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
    typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
    typedef tl_driver #(.Cfg(Cfg), .TA(TA), .TT(TT)) drv_t;

    // Number of source IDs in use.
    localparam int unsigned NumSrc = (MaxOutstanding < (2 ** Cfg.MstWidth)) ? MaxOutstanding :
                                     (2 ** Cfg.MstWidth);

    drv_t drv;
    // Free source IDs. `get()` blocks when none is free.
    mailbox #(int unsigned) free_src;
    // Max random cycles with `d_ready` low; a test may change it between phases.
    int unsigned            max_d_stall = MaxDStall;
    // Byte range of the request in flight on each source, for `NoAddrOverlap`.
    bit    busy[NumSrc];
    addr_t busy_lo[NumSrc];
    addr_t busy_hi[NumSrc];

    function new(virtual tl_if #(.Cfg(Cfg)) tl);
      drv      = new(tl);
      free_src = new();
      init_src_pool();
    endfunction

    /// Empty the pool, then fill it with IDs 0..NumSrc-1.
    function void init_src_pool();
      int unsigned s;
      // Empty loop body on purpose.
      while (free_src.try_get(s) > 0) ;
      for (int unsigned i = 0; i < NumSrc; i++) void'(free_src.try_put(i));
    endfunction

    function void reset();
      drv.reset_master();
      init_src_pool();
      foreach (busy[i]) busy[i] = 1'b0;
    endfunction

    /// True if `b` touches a byte of a request in flight.
    function automatic bit overlaps(input a_beat_t b);
      addr_t hi = b.address + addr_t'((1 << b.size) - 1); // aligned, so this does not wrap
      foreach (busy[i]) if (busy[i] && (b.address <= busy_hi[i]) && (busy_lo[i] <= hi)) return 1;
      return 0;
    endfunction

    /// Byte lanes used by an aligned access (§4.5).
    function automatic mask_t nat_mask(size_t size, addr_t addr);
      mask_t       m = '0;
      int unsigned n = 1 << size;
      int unsigned off = addr % Cfg.DataWidth;
      for (int unsigned b = 0; b < Cfg.DataWidth; b++) if ((b >= off) && (b < off + n)) m[b] = 1'b1;
      return m;
    endfunction

    /// Where a request goes, given its aligned address in the window. Default: there. Override it
    /// to spread the window over several regions. It must map no two addresses to one, and move
    /// aligned blocks of at least `2**Cfg.MaxSize` bytes, so that a message stays in one piece.
    virtual function addr_t map_addr(input addr_t addr);
      return addr;
    endfunction

    /// Make one legal random request.
    function automatic a_beat_t rand_a_beat();
      a_beat_t     b = new;
      a_opcode_e   op;
      a_opcode_e   ops[$] = '{Get, PutFullData, PutPartialData};
      int unsigned max_size;
      size_t       size;
      // Atomics and hints only where the link has them, and never with `MemOpsOnly`.
      if (!MemOpsOnly && Cfg.Atomics) begin
        ops.push_back(ArithmeticData);
        ops.push_back(LogicalData);
      end
      if (!MemOpsOnly && Cfg.Hints) ops.push_back(Intent);
      op       = ops[$urandom_range(0, ops.size()-1)];
      // Up to MaxBurstBeats, capped by the link.
      max_size = $clog2(Cfg.DataWidth) + $clog2(MaxBurstBeats);
      if (max_size > Cfg.MaxSize) max_size = Cfg.MaxSize;
      size = size_t'($urandom_range(0, max_size));
      if (a_opcode_is_atomic(op) && (size > Cfg.AtomicSize)) size = size_t'(Cfg.AtomicSize);

      b.opcode = op;
      // Arithmetic: MIN..ADD, logical: XOR..SWAP, Intent: prefetch read or write.
      case (op)
        ArithmeticData: b.param = 3'($urandom_range(0, 4));
        LogicalData: b.param = 3'($urandom_range(0, 3));
        Intent: b.param = 3'($urandom_range(0, 1));
        default: b.param = '0;
      endcase
      b.size    = size;
      b.source  = '0; // set later from the source pool
      // Limit to the address range, then align to the size.
      b.address = addr_t'($urandom);
      if (AddrSpaceBytes != 0) b.address = addr_t'(AddrBase) |
                                           (b.address & addr_t'(AddrSpaceBytes - 1));
      b.address = map_addr(b.address & ~((addr_t'(1) << size) - 1));
      b.mask    = (op == PutPartialData) ? (nat_mask(size, b.address) & mask_t'($urandom)) :
                  nat_mask(size, b.address);
      for (int unsigned l = 0; l < Cfg.DataWidth; l++) b.data[8*l +: 8] = 8'($urandom);
      // Roll 1..100, so 0% never sets it.
      b.corrupt = a_opcode_has_data(op) && ($urandom_range(1, 100) <= CorruptPct);
      return b;
    endfunction

    /// Send all beats of one request.
    task automatic send_a_msg(input a_beat_t b);
      int unsigned a_nb = tl_num_beats(a_opcode_has_data(b.opcode), int'(b.size), Cfg.DataWidth);
      for (int unsigned i = 0; i < a_nb; i++) begin
        a_beat_t bb = new;
        bb.opcode  = b.opcode;
        bb.param   = b.param;
        bb.size    = b.size;
        bb.source  = b.source;
        bb.address = b.address;
        bb.mask    = b.mask;
        // Beat 0 has the roll from `rand_a_beat()`; no roll at 0%, so tests keep their streams.
        bb.corrupt = (i == 0) ? b.corrupt :
                     a_opcode_has_data(b.opcode) &&
                     (CorruptPct > 0) &&
                     ($urandom_range(1, 100) <= CorruptPct);
        bb.data    = b.data + i; // only data and `corrupt` change between beats
        // No roll at 0, so tests keep their random streams.
        if ((i > 0) && (MaxAStall > 0)) repeat ($urandom_range(0, MaxAStall)) drv.cycle_end();
        drv.send_a(bb);
      end
    endtask

    /// Receive all beats of the next response, whichever source it is for, and return its source.
    task automatic recv_d_msg(output int unsigned src);
      d_beat_t     db;
      int unsigned d_nb;
      repeat ($urandom_range(0, max_d_stall)) drv.cycle_end(); // random backpressure
      drv.recv_d(db);
      src  = int'(db.source);
      d_nb = tl_num_beats(d_opcode_has_data(db.opcode), int'(db.size), Cfg.DataWidth);
      for (int unsigned i = 1; i < d_nb; i++) begin
        repeat ($urandom_range(0, max_d_stall)) drv.cycle_end();
        drv.recv_d(db);
      end
    endtask

    /// Send one request and receive its response. Both run at once: a slave may answer in the cycle
    /// of the first A beat, and take A only while `d_ready` is high (§4.2).
    task automatic send_msg(input a_beat_t b);
      int unsigned src;
      fork
        send_a_msg(b);
        recv_d_msg(src);
      join
    endtask

    /// Send `n_txn` random requests and wait for all responses.
    task automatic run(input int unsigned n_txn);
      fork
        begin : requester
          for (int unsigned i = 0; i < n_txn; i++) begin
            int unsigned src;
            a_beat_t     b;
            repeat ($urandom_range(0, 2)) drv.cycle_end(); // random idle cycles
            free_src.get(src); // waits for a free source
            // With no room left, wait a cycle per try, so requests in flight can finish.
            b = rand_a_beat();
            while (NoAddrOverlap && overlaps(b)) begin
              drv.cycle_end();
              b = rand_a_beat();
            end
            b.source     = source_t'(src);
            busy[src]    = NoAddrOverlap;
            busy_lo[src] = b.address;
            busy_hi[src] = b.address + addr_t'((1 << b.size) - 1);
            send_a_msg(b);
          end
        end
        begin : responder
          for (int unsigned i = 0; i < n_txn; i++) begin
            int unsigned src;
            recv_d_msg(src);
            busy[src] = 1'b0;
            free_src.put(src);
          end
        end
      join
    endtask

    /// Send exactly this request, e.g. an illegal one.
    task automatic send_directed(input a_beat_t b);
      send_msg(b);
    endtask
  endclass

  // ------------------------------------------------------------------------------------------------
  // Random slave
  // ------------------------------------------------------------------------------------------------

  /// Accepts requests and sends legal responses, in order or (with `OutOfOrder`) in random order.
  /// Holds up to `MaxOutstanding` unanswered requests.
  class tl_rand_slave #(
    parameter tl_cfg_t     Cfg            = TlDefaultCfg,
    parameter time         TA             = 0ns,
    parameter time         TT             = 0ns,
    parameter int unsigned DeniedPct      = 10, // % of responses with `denied` set
    parameter int unsigned CorruptPct     = 0,  // % of other data beats with `corrupt` set
    parameter int unsigned MaxStall       = 3,  // max random stall, in cycles
    parameter int unsigned MaxOutstanding = 1,  // max unanswered requests
    parameter bit          OutOfOrder     = 0,  // answer requests in random order
    parameter bit          RandSink       = 0   // answer each request with a random `sink`
  );

    typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
    typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
    typedef tl_driver #(.Cfg(Cfg), .TA(TA), .TT(TT)) drv_t;

    drv_t    drv;
    // Unanswered requests (first beat of each).
    a_beat_t pend_q[$];

    function new(virtual tl_if #(.Cfg(Cfg)) tl);
      drv = new(tl);
    endfunction

    function void reset();
      drv.reset_slave();
      pend_q.delete();
    endfunction

    /// Accept requests while there is room.
    task automatic accept();
      forever begin
        a_beat_t     ab;
        int unsigned a_nb;
        wait (pend_q.size() < MaxOutstanding);
        repeat ($urandom_range(0, MaxStall)) drv.cycle_end(); // random stall
        drv.recv_a(ab);
        a_nb = tl_num_beats(a_opcode_has_data(ab.opcode), int'(ab.size), Cfg.DataWidth);
        for (int unsigned i = 1; i < a_nb; i++) drv.recv_a(ab); // rest of the burst
        pend_q.push_back(ab);
      end
    endtask

    /// Answer unanswered requests.
    task automatic respond();
      forever begin
        a_beat_t     ab;
        d_opcode_e   dop;
        int unsigned d_nb, idx;
        logic        deny;
        logic [Cfg.SlvWidth-1:0] sink;

        wait (pend_q.size() > 0);
        idx = OutOfOrder ? $urandom_range(0, pend_q.size() - 1) : 0;
        ab  = pend_q[idx];
        pend_q.delete(idx);

        dop  = a_to_d_opcode(ab.opcode);
        d_nb = tl_num_beats(d_opcode_has_data(dop), int'(ab.size), Cfg.DataWidth);
        deny = ($urandom_range(1, 100) <= DeniedPct); // same for every beat of the burst
        // No roll without `RandSink`, so tests keep their random streams.
        sink = RandSink ? (Cfg.SlvWidth)'($urandom) : '0;

        repeat ($urandom_range(0, MaxStall)) drv.cycle_end(); // random latency
        for (int unsigned i = 0; i < d_nb; i++) begin
          d_beat_t db = new;
          db.opcode  = dop;
          db.param   = '0;
          db.size    = ab.size;
          db.source  = ab.source;
          db.sink    = sink;
          db.denied  = deny;
          // Denied data must be corrupt. No roll at 0%, so other tests keep their random streams.
          db.corrupt = d_opcode_has_data(dop) &&
                       (deny || ((CorruptPct > 0) && ($urandom_range(1, 100) <= CorruptPct)));
          db.data    = $urandom;
          drv.send_d(db);
        end
      end
    endtask

    /// Serve requests forever.
    task automatic run();
      fork
        accept();
        respond();
      join
    endtask
  endclass

  // ------------------------------------------------------------------------------------------------
  // Passive monitor
  // ------------------------------------------------------------------------------------------------

  /// Puts every accepted A and D beat into a mailbox. Drives nothing. `monitor()` starts in the
  /// background and returns.
  class tl_monitor #(
    parameter tl_cfg_t Cfg = TlDefaultCfg,
    parameter time     TA  = 0ns,
    parameter time     TT  = 0ns
  );
    typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
    typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
    typedef tl_driver #(.Cfg(Cfg), .TA(TA), .TT(TT)) drv_t;

    drv_t drv;
    mailbox #(a_beat_t) a_mbx;
    mailbox #(d_beat_t) d_mbx;

    function new(
      virtual tl_if #(.Cfg(Cfg)) tl,
      mailbox #(a_beat_t)        a_mbx,
      mailbox #(d_beat_t)        d_mbx
    );
      drv        = new(tl);
      this.a_mbx = a_mbx;
      this.d_mbx = d_mbx;
    endfunction

    task automatic monitor();
      fork
        forever begin
          a_beat_t b;
          drv.mon_a(b);
          a_mbx.put(b);
        end
        forever begin
          d_beat_t b;
          drv.mon_d(b);
          d_mbx.put(b);
        end
      join_none
    endtask
  endclass

  // ------------------------------------------------------------------------------------------------
  // Scoreboard
  // ------------------------------------------------------------------------------------------------

  /// Reads the monitor's beats, keeps its own copy of memory, and checks each response: opcode,
  /// size, `denied`, and read data. Responses are matched to requests by source, so they may come
  /// in any order. A request for which `expect_denied()` is true must be denied and has no effect;
  /// override it in a subclass, e.g. for unmapped addresses.
  ///
  /// Supports every TL-UH opcode. Writes and atomics take effect when the request is accepted, so no
  /// read may overlap a write in flight: use `tl_rand_master` with `NoAddrOverlap`. An atomic must
  /// return the data from before its own write; an Intent has no effect. Atomics are checked up to
  /// 128 bytes, bursts included.
  class tl_scoreboard #(parameter tl_cfg_t Cfg = TlDefaultCfg);
    `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
    typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
    typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
    localparam int unsigned ByteW          = Cfg.DataWidth;
    localparam int unsigned NumSrc         = 2 ** Cfg.MstWidth;
    // Bytes of the largest atomic checked, and of an atomic's response.
    localparam int unsigned MaxAtomicBytes = (Cfg.MaxSize < 7) ? (2 ** Cfg.MaxSize) : 128;
    localparam int unsigned OldBytes       = (MaxAtomicBytes > ByteW) ? MaxAtomicBytes : ByteW;

    logic [7:0]         gmem[addr_t];
    mailbox #(a_beat_t) a_mbx;
    mailbox #(d_beat_t) d_mbx;

    // Requests waiting for their response, by source, and their sources in request order.
    bit          pend[NumSrc];
    a_beat_t     pend_a[NumSrc];             // first A beat
    bit          pend_deny[NumSrc];          // the response must be denied
    logic [7:0]  pend_old[NumSrc][OldBytes]; // an atomic's bytes before its write, from `base`
    int unsigned order_q[$];

    // The testbench turns these counts into pass/fail.
    int unsigned n_msgs = 0;      // responses checked
    int unsigned n_beats = 0;     // D beats checked
    int unsigned n_reordered = 0; // responses that overtook an older request
    int unsigned n_errors = 0;

    function new(mailbox #(a_beat_t) a_mbx, mailbox #(d_beat_t) d_mbx);
      this.a_mbx = a_mbx;
      this.d_mbx = d_mbx;
    endfunction

    function automatic void error(input string msg);
      n_errors++;
      $display("[tl_scoreboard] ERROR: %s", msg);
    endfunction

    /// Number of requests still waiting for a response.
    function automatic int unsigned n_pending();
      return order_q.size();
    endfunction

    /// A request, for error messages: opcode, bytes, address and source.
    function automatic string req_str(input a_beat_t a);
      return $sformatf("%s of %0d B at 0x%0h from source %0d", a.opcode.name(), 1 << a.size,
                       a.address, a.source);
    endfunction

    /// True if the slave must deny this request. Default: never.
    virtual function bit expect_denied(input a_beat_t a0);
      return 1'b0;
    endfunction

    function automatic logic [7:0] rd(input addr_t a);
      return gmem.exists(a) ? gmem[a] : 8'h00;
    endfunction

    /// Byte lanes used by an aligned access (§4.5).
    function automatic mask_t nat_mask(input size_t size, input addr_t addr);
      mask_t       m = '0;
      int unsigned n = 1 << size;
      int unsigned off = addr % ByteW;
      for (int unsigned b = 0; b < ByteW; b++) if ((b >= off) && (b < off + n)) m[b] = 1'b1;
      return m;
    endfunction

    /// Apply one Put beat to memory. Other opcodes do nothing.
    function automatic void apply_write_beat(
      input a_opcode_e   op,
      input addr_t       base,
      input int unsigned idx,
      input a_beat_t     b
    );
      if ((op == PutFullData) || (op == PutPartialData)) for (
          int unsigned l = 0;
          l < ByteW;
          l++
      ) if (b.mask[l]) gmem[base+idx*ByteW+l] = b.data[8*l +: 8];
    endfunction

    /// Apply an atomic, given all its beats, to memory and keep the old bytes for its response. The
    /// operand is the `2**size` bytes from the access's first lane, least significant first.
    function automatic void apply_atomic(input a_beat_t beats[$]);
      a_beat_t       a = beats[0];
      int unsigned   off = a.address % ByteW;
      int unsigned   n = 1 << a.size;
      addr_t         base = a.address & ~addr_t'(ByteW - 1);
      logic [1023:0] x = '0, y = '0, r;
      int unsigned   top = 8 * n - 1;
      for (int unsigned k = 0; k < OldBytes; k++) pend_old[a.source][k] = rd(base + k);
      for (int unsigned i = 0; i < n; i++) begin
        x[8*i +: 8] = beats[(off+i)/ByteW].data[8*((off+i)%ByteW) +: 8];
        y[8*i +: 8] = rd(base + off + i);
      end
      if (a.opcode == LogicalData) begin
        case (a.param)
          LogicXor: r = x ^ y;
          LogicOr: r = x | y;
          LogicAnd: r = x & y;
          default: r = x;
        endcase
      end else begin
        // Signed: compare with the sign bits flipped, which orders two's complement as unsigned.
        logic [1023:0] xs = x ^ (1024'(1) << top), ys = y ^ (1024'(1) << top);
        case (a.param)
          ArithMin: r = (xs < ys) ? x : y;
          ArithMax: r = (xs > ys) ? x : y;
          ArithMinU: r = (x < y) ? x : y;
          ArithMaxU: r = (x > y) ? x : y;
          default: r = x + y;
        endcase
      end
      for (int unsigned i = 0; i < n; i++) gmem[base+off+i] = r[8*i +: 8];
    endfunction

    /// Check one D beat against the expected response.
    function automatic void check_d_beat(
      input a_beat_t     a0,
      input addr_t       base,
      input int unsigned idx,
      input d_beat_t     d,
      input d_opcode_e   dop,
      input bit          deny
    );
      n_beats++;
      if (d.opcode !== dop) error($sformatf("%s: D opcode %0d != expected %0d", req_str(a0),
                                            d.opcode, dop));
      if (d.size !== a0.size) error($sformatf("%s: D size %0d != request size %0d", req_str(a0),
                                              d.size, a0.size));
      if (d.denied !== deny) error($sformatf("%s: denied %0b, expected %0b", req_str(a0), d.denied,
                                             deny));
      if (deny && d_opcode_has_data(dop) && (d.corrupt !== 1'b1)) begin
        error($sformatf("%s, beat %0d: denied data beat is not corrupt", req_str(a0), idx));
      end
      // Reads: compare only the requested byte lanes. An atomic returns the bytes from before it.
      if (d_opcode_has_data(dop) && !deny) begin
        mask_t am = nat_mask(a0.size, a0.address);
        for (int unsigned l = 0; l < ByteW; l++) if (am[l]) begin
          logic [7:0] exp = a_opcode_is_atomic(a0.opcode) ? pend_old[a0.source][idx*ByteW+l] :
                            rd(base + idx * ByteW + l);
          if (d.data[8*l +: 8] !== exp) begin
            error($sformatf("%s, beat %0d lane %0d: read 0x%02x != expected 0x%02x", req_str(a0),
                            idx, l, d.data[8*l +: 8], exp));
          end
        end
      end
    endfunction

    /// Requests: update memory and record the request under its source.
    task automatic run_a();
      forever begin
        a_beat_t     a0;
        int unsigned src, a_nb;
        addr_t       base;
        a_mbx.get(a0);
        src  = int'(a0.source);
        base = a0.address & ~addr_t'(ByteW - 1);
        a_nb = tl_num_beats(a_opcode_has_data(a0.opcode), int'(a0.size), ByteW);
        if (pend[src]) error($sformatf("%s: new request while %s is pending", req_str(a0),
                                       req_str(pend_a[src])));
        pend[src]      = 1'b1;
        pend_a[src]    = a0;
        pend_deny[src] = expect_denied(a0);
        order_q.push_back(src);
        // A denied request has no effect (§4.4). Beats of different messages do not interleave, so
        // the next beats belong to this one. An atomic takes effect once all its beats are in.
        if (a_opcode_is_atomic(a0.opcode)) begin
          a_beat_t beats[$];
          beats.push_back(a0);
          for (int unsigned i = 1; i < a_nb; i++) begin
            a_beat_t ai;
            a_mbx.get(ai);
            beats.push_back(ai);
          end
          if (!pend_deny[src] && ((1 << a0.size) > MaxAtomicBytes)) begin
            error($sformatf("%s: atomics above %0d bytes are not supported", req_str(a0),
                            MaxAtomicBytes));
          end else if (!pend_deny[src]) apply_atomic(beats);
        end else begin
          if (!pend_deny[src]) apply_write_beat(a0.opcode, base, 0, a0);
          for (int unsigned i = 1; i < a_nb; i++) begin
            a_beat_t ai;
            a_mbx.get(ai);
            if (!pend_deny[src]) apply_write_beat(a0.opcode, base, i, ai);
          end
        end
      end
    endtask

    /// Responses: find the request by source, then check every beat.
    task automatic run_d();
      forever begin
        d_beat_t     d0;
        a_beat_t     a0;
        d_opcode_e   dop;
        int unsigned src, d_nb;
        addr_t       base;
        d_mbx.get(d0);
        src = int'(d0.source);
        // A response may be accepted in the same cycle as its request (§4.2), so the request can
        // still be on its way through `run_a()`.
        wait (pend[src]);
        a0   = pend_a[src];
        base = a0.address & ~addr_t'(ByteW - 1);
        dop  = a_to_d_opcode(a0.opcode);
        d_nb = tl_num_beats(d_opcode_has_data(dop), int'(a0.size), ByteW);
        check_d_beat(a0, base, 0, d0, dop, pend_deny[src]);
        for (int unsigned i = 1; i < d_nb; i++) begin
          d_beat_t di;
          d_mbx.get(di);
          if (di.source !==
              d0.source) error($sformatf("D beat %0d has source %0d, first beat had %0d", i,
                                         di.source, d0.source));
          check_d_beat(a0, base, i, di, dop, pend_deny[src]);
        end
        if (order_q[0] != src) n_reordered++;
        foreach (order_q[i]) begin
          if (order_q[i] == src) begin
            order_q.delete(i);
            break;
          end
        end
        pend[src] = 1'b0;
        n_msgs++;
      end
    endtask

    /// Check requests and responses forever.
    task automatic run();
      fork
        run_a();
        run_d();
      join
    endtask
  endclass

endpackage
