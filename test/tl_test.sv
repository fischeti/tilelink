// TileLink DV package, plain SystemVerilog (runs on Verilator 5.050).
//
//   `tl_a_beat`, `tl_d_beat` : one beat on A / D
//   `tl_driver`              : drives and samples a `virtual TileLink`, for either side of the bus
//   `tl_rand_master`         : sends legal random requests, up to `MaxOutstanding` in flight
//   `tl_rand_slave`          : answers requests, optionally out of order, with random stalls
//   `tl_monitor`             : sends every accepted A/D beat to two mailboxes
//   `tl_scoreboard`          : checks responses against its own copy of memory

`include "tilelink/typedef.svh"

package tl_test;

  import tl_pkg::*;

  // ------------------------------------------------------------------------------------------------
  // Transactions
  // ------------------------------------------------------------------------------------------------

  /// One beat on the A channel.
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

  /// Drives and samples one `TileLink` interface. Outputs change `TA` after the clock edge; inputs
  /// are sampled `TT` after it.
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

    task cycle_start; #TT; endtask
    task cycle_end;   @(posedge tl.clk_i); endtask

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

    /// Slave: receive one A beat.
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

    /// Master: receive one D beat.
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

    /// Passive: wait for the next accepted A beat.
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

    /// Passive: wait for the next accepted D beat.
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

  /// Sends legal random requests and receives their responses, in any order. Each request takes a
  /// free source ID; the number of IDs limits how many are in flight.
  class tl_rand_master #(
    parameter tl_cfg_t     cfg           = TlDefaultCfg,
    parameter tl_level_e   Level         = UH,
    parameter time         TA            = 0ns,
    parameter time         TT            = 0ns,
    parameter int unsigned MaxBurstBeats  = 4,
    parameter int unsigned CorruptPct     = 0,  // % of data beats with `corrupt` set
    parameter bit          MemOpsOnly     = 0,  // only Get / PutFullData / PutPartialData
    parameter int unsigned AddrSpaceBytes = 0,  // keep addresses below N (power of two); 0 = no limit.
                                                // A small range makes reads hit earlier writes.
    parameter int unsigned MaxOutstanding = 1   // max requests in flight, at most 2**MstWidth
  );
    `TL_TYPEDEF_FIELDS_ANON_T(cfg)

    typedef tl_a_beat #(.cfg(cfg)) a_beat_t;
    typedef tl_d_beat #(.cfg(cfg)) d_beat_t;
    typedef tl_driver #(.cfg(cfg), .TA(TA), .TT(TT)) drv_t;

    // Number of source IDs in use.
    localparam int unsigned NumSrc = (MaxOutstanding < (2**cfg.MstWidth)) ? MaxOutstanding
                                                                          : (2**cfg.MstWidth);

    drv_t drv;
    // Free source IDs. `get()` blocks when none is free.
    mailbox #(int unsigned) free_src;

    function new(virtual TileLink #(.cfg(cfg)) tl);
      drv      = new(tl);
      free_src = new();
      init_src_pool();
    endfunction

    /// Empty the pool, then fill it with IDs 0..NumSrc-1.
    function void init_src_pool();
      int unsigned s;
      // Empty loop body on purpose.
      while (free_src.try_get(s) > 0)
        ;
      for (int unsigned i = 0; i < NumSrc; i++) void'(free_src.try_put(i));
    endfunction

    function void reset();
      drv.reset_master();
      init_src_pool();
    endfunction

    /// Byte lanes used by an aligned access (§4.5).
    function automatic mask_t nat_mask(size_t size, addr_t addr);
      mask_t       m   = '0;
      int unsigned n   = 1 << size;
      int unsigned off = addr % cfg.DataWidth;
      for (int unsigned b = 0; b < cfg.DataWidth; b++)
        if (b >= off && b < off + n) m[b] = 1'b1;
      return m;
    endfunction

    /// Make one legal random request.
    function automatic a_beat_t rand_a_beat();
      a_beat_t     b = new;
      a_opcode_e   op;
      int unsigned max_size;
      size_t       size;
      // TL-UL and `MemOpsOnly` allow only Get and Put.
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
      // TL-UL: one beat. TL-UH: up to MaxBurstBeats.
      max_size = (Level == UL) ? $clog2(cfg.DataWidth) : $clog2(cfg.DataWidth) + $clog2(MaxBurstBeats);
      size     = size_t'($urandom_range(0, max_size));

      b.opcode  = op;
      b.param   = '0;
      b.size    = size;
      b.source  = '0;  // set later from the source pool
      // Limit to the address range, then align to the size.
      b.address = addr_t'($urandom);
      if (AddrSpaceBytes != 0) b.address = b.address & addr_t'(AddrSpaceBytes - 1);
      b.address = b.address & ~((addr_t'(1) << size) - 1);
      b.mask    = (op == PutPartialData) ? (nat_mask(size, b.address) & mask_t'($urandom))
                                         : nat_mask(size, b.address);
      b.data    = $urandom;
      // Roll 1..100, so 0% never sets it.
      b.corrupt = a_opcode_has_data(op) && ($urandom_range(1, 100) <= CorruptPct);
      return b;
    endfunction

    /// Send all beats of one request.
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
        bb.data    = b.data + i;  // only data changes between beats
        drv.send_a(bb);
      end
    endtask

    /// Receive all beats of the next response, whichever source it is for, and return its source.
    task automatic recv_d_msg(output int unsigned src);
      d_beat_t     db;
      int unsigned d_nb;
      drv.recv_d(db);
      src  = int'(db.source);
      d_nb = tl_num_beats(d_opcode_has_data(db.opcode), int'(db.size), cfg.DataWidth);
      for (int unsigned i = 1; i < d_nb; i++) drv.recv_d(db);
    endtask

    /// Send one request, then receive its response.
    task automatic send_msg(input a_beat_t b);
      int unsigned src;
      send_a_msg(b);
      recv_d_msg(src);
    endtask

    /// Send `n_txn` random requests and wait for all responses.
    task automatic run(input int unsigned n_txn);
      fork
        begin : requester
          for (int unsigned i = 0; i < n_txn; i++) begin
            int unsigned src;
            a_beat_t     b = rand_a_beat();
            repeat ($urandom_range(0, 2)) drv.cycle_end();  // random idle cycles
            free_src.get(src);                              // waits for a free source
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
    parameter tl_cfg_t     cfg            = TlDefaultCfg,
    parameter time         TA             = 0ns,
    parameter time         TT             = 0ns,
    parameter int unsigned DeniedPct      = 10,  // % of responses with `denied` set
    parameter int unsigned MaxStall       = 3,   // max random stall, in cycles
    parameter int unsigned MaxOutstanding = 1,   // max unanswered requests
    parameter bit          OutOfOrder     = 0    // answer requests in random order
  );

    typedef tl_a_beat #(.cfg(cfg)) a_beat_t;
    typedef tl_d_beat #(.cfg(cfg)) d_beat_t;
    typedef tl_driver #(.cfg(cfg), .TA(TA), .TT(TT)) drv_t;

    drv_t    drv;
    // Unanswered requests (first beat of each).
    a_beat_t pend_q[$];

    function new(virtual TileLink #(.cfg(cfg)) tl);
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
        repeat ($urandom_range(0, MaxStall)) drv.cycle_end();  // random stall
        drv.recv_a(ab);
        a_nb = tl_num_beats(a_opcode_has_data(ab.opcode), int'(ab.size), cfg.DataWidth);
        for (int unsigned i = 1; i < a_nb; i++) drv.recv_a(ab);  // rest of the burst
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

        wait (pend_q.size() > 0);
        idx = OutOfOrder ? $urandom_range(0, pend_q.size() - 1) : 0;
        ab  = pend_q[idx];
        pend_q.delete(idx);

        dop  = a_to_d_opcode(ab.opcode);
        d_nb = tl_num_beats(d_opcode_has_data(dop), int'(ab.size), cfg.DataWidth);
        deny = ($urandom_range(1, 100) <= DeniedPct);  // same for every beat of the burst

        repeat ($urandom_range(0, MaxStall)) drv.cycle_end();  // random latency
        for (int unsigned i = 0; i < d_nb; i++) begin
          d_beat_t db = new;
          db.opcode  = dop;
          db.param   = '0;
          db.size    = ab.size;
          db.source  = ab.source;
          db.sink    = '0;
          db.denied  = deny;
          db.corrupt = deny && d_opcode_has_data(dop);  // denied data must be corrupt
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
    parameter tl_cfg_t cfg = TlDefaultCfg,
    parameter time     TA  = 0ns,
    parameter time     TT  = 0ns
  );
    typedef tl_a_beat #(.cfg(cfg))              a_beat_t;
    typedef tl_d_beat #(.cfg(cfg))              d_beat_t;
    typedef tl_driver #(.cfg(cfg), .TA(TA), .TT(TT)) drv_t;

    drv_t                drv;
    mailbox #(a_beat_t)  a_mbx;
    mailbox #(d_beat_t)  d_mbx;

    function new(virtual TileLink #(.cfg(cfg)) tl,
                 mailbox #(a_beat_t) a_mbx,
                 mailbox #(d_beat_t) d_mbx);
      drv         = new(tl);
      this.a_mbx  = a_mbx;
      this.d_mbx  = d_mbx;
    endfunction

    task automatic monitor();
      fork
        forever begin a_beat_t b; drv.mon_a(b); a_mbx.put(b); end
        forever begin d_beat_t b; drv.mon_d(b); d_mbx.put(b); end
      join_none
    endtask
  endclass

  // ------------------------------------------------------------------------------------------------
  // Scoreboard
  // ------------------------------------------------------------------------------------------------

  /// Reads the monitor's beats, keeps its own copy of memory, and checks each response: opcode,
  /// size, source, not denied, and read data.
  ///
  /// Supports Get, PutFullData and PutPartialData only. Expects responses in request order, so use it
  /// with one request in flight.
  class tl_scoreboard #(
    parameter tl_cfg_t cfg = TlDefaultCfg
  );
    `TL_TYPEDEF_FIELDS_ANON_T(cfg)
    typedef tl_a_beat #(.cfg(cfg)) a_beat_t;
    typedef tl_d_beat #(.cfg(cfg)) d_beat_t;
    localparam int unsigned ByteW = cfg.DataWidth;

    logic [7:0]          gmem [addr_t];
    mailbox #(a_beat_t)  a_mbx;
    mailbox #(d_beat_t)  d_mbx;

    // The testbench turns these counts into pass/fail.
    int unsigned n_msgs   = 0;  // responses checked
    int unsigned n_beats  = 0;  // D beats checked
    int unsigned n_errors = 0;

    // Optional text printed before and after each error line (e.g. ANSI color codes).
    string log_style = "";
    string log_reset = "";

    function new(mailbox #(a_beat_t) a_mbx, mailbox #(d_beat_t) d_mbx);
      this.a_mbx = a_mbx;
      this.d_mbx = d_mbx;
    endfunction

    function automatic logic [7:0] rd(input addr_t a);
      return gmem.exists(a) ? gmem[a] : 8'h00;
    endfunction

    /// Byte lanes used by an aligned access (§4.5).
    function automatic mask_t nat_mask(input size_t size, input addr_t addr);
      mask_t       m   = '0;
      int unsigned n   = 1 << size;
      int unsigned off = addr % ByteW;
      for (int unsigned b = 0; b < ByteW; b++)
        if (b >= off && b < off + n) m[b] = 1'b1;
      return m;
    endfunction

    /// Apply one Put beat to memory. Other opcodes do nothing.
    function automatic void apply_write_beat(input a_opcode_e op, input addr_t base,
                                             input int unsigned idx, input a_beat_t b);
      if ((op == PutFullData) || (op == PutPartialData))
        for (int unsigned l = 0; l < ByteW; l++)
          if (b.mask[l]) gmem[base + idx*ByteW + l] = b.data[8*l +: 8];
    endfunction

    /// Check one D beat against the expected response.
    function automatic void check_d_beat(input a_beat_t a0, input addr_t base, input int unsigned idx,
                                         input d_beat_t d, input d_opcode_e dop);
      n_beats++;
      if (d.opcode !== dop) begin
        n_errors++;
        $display("%s[tl_scoreboard] ERROR: src %0d: D opcode %0d != expected %0d%s",
                 log_style, a0.source, d.opcode, dop, log_reset);
      end
      if (d.size !== a0.size) begin
        n_errors++;
        $display("%s[tl_scoreboard] ERROR: src %0d: D size %0d != request size %0d%s",
                 log_style, a0.source, d.size, a0.size, log_reset);
      end
      if (d.source !== a0.source) begin
        n_errors++;
        $display("%s[tl_scoreboard] ERROR: D source %0d != request source %0d%s",
                 log_style, d.source, a0.source, log_reset);
      end
      if (d.denied !== 1'b0) begin
        n_errors++;
        $display("%s[tl_scoreboard] ERROR: src %0d: unexpected denied response%s",
                 log_style, a0.source, log_reset);
      end
      // Reads: compare only the requested byte lanes.
      if (d_opcode_has_data(dop)) begin
        mask_t am = nat_mask(a0.size, a0.address);
        for (int unsigned l = 0; l < ByteW; l++)
          if (am[l]) begin
            logic [7:0] exp = rd(base + idx*ByteW + l);
            if (d.data[8*l +: 8] !== exp) begin
              n_errors++;
              $display("%s[tl_scoreboard] ERROR: src %0d beat %0d lane %0d: read 0x%02x != expected 0x%02x%s",
                       log_style, a0.source, idx, l, d.data[8*l +: 8], exp, log_reset);
            end
          end
      end
    endfunction

    /// For each request: update memory, then check the response.
    task automatic run();
      a_beat_t a0;
      forever begin
        a_opcode_e   op;
        d_opcode_e   dop;
        int unsigned a_nb, d_nb;
        addr_t       base;

        a_mbx.get(a0);
        op   = a0.opcode;
        base = a0.address & ~addr_t'(ByteW-1);
        a_nb = tl_num_beats(a_opcode_has_data(op), int'(a0.size), ByteW);
        apply_write_beat(op, base, 0, a0);
        for (int unsigned i = 1; i < a_nb; i++) begin
          a_beat_t ai;
          a_mbx.get(ai);
          apply_write_beat(op, base, i, ai);
        end

        dop  = a_to_d_opcode(op);
        d_nb = tl_num_beats(d_opcode_has_data(dop), int'(a0.size), ByteW);
        for (int unsigned i = 0; i < d_nb; i++) begin
          d_beat_t db;
          d_mbx.get(db);
          check_d_beat(a0, base, i, db, dop);
        end
        n_msgs++;
      end
    endtask
  endclass

endpackage
