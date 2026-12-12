// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// Random AXI4 master for tb_tl_from_axi, with its own reference memory. `run(n)` sends `n`
// transactions on IDs 0 to `NumIds - 1`, up to `MaxTxn` in flight and any number on one ID:
// INCR bursts, unaligned and narrow ones too, WRAP and FIXED bursts, and with `Atomics` atomic
// loads, stores and swaps, plus AtomicCompare and big-endian ones that the slave must refuse.
// Transactions in flight never touch the same bytes, so each one's result is known when it is
// made. Requests go out with random gaps up to `MaxStall` cycles, R and B are taken with random
// stalls, none while `ideal_i` is high; W may go out before its AW.
//
// It checks the slave: R and B only for a request taken, in request order per ID, `last` on
// exactly the last R beat, the data of each R beat on the bytes it asks for, valid and payload
// held until taken. Every access to the beats in [`ErrBase`, `ErrBase + ErrBytes`) and every
// refused atomic must get SLVERR and have no effect, everything else OKAY. Each failed check is an
// `$error`.
//
// `push` queues one transaction, for directed tests.

`include "tilelink/axi_typedef.svh"

module axi_rand_master #(
  parameter  tl_axi_pkg::axi_cfg_t Cfg       = tl_axi_pkg::AxiDefaultCfg,
  parameter  int unsigned          MaxTxn    = 8,    // in flight
  parameter  int unsigned          NumIds    = 2,
  parameter  int unsigned          MaxStall  = 0,
  parameter  int unsigned          AddrBytes = 1024, // addresses used, from 0
  parameter  int unsigned          MaxBeats  = 16,   // of an INCR or FIXED burst
  parameter  bit Atomics = 1'b1,                     // the slave runs atomics
  parameter  longint unsigned ErrBase   = 0,
  parameter  longint unsigned ErrBytes  = 0,
  // Bytes in [`LaneBase`, `LaneBase + LaneBytes`) read their byte lane, and writes to them are lost.
  parameter  longint unsigned LaneBase  = 0,
  parameter  longint unsigned LaneBytes = 0,
  localparam type             req_t     = `TL_AXI_REQ_T(Cfg),
  localparam type             rsp_t     = `TL_AXI_RSP_T(Cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic ideal_i,
  output req_t req_o,
  input  rsp_t rsp_i
);
  import tl_axi_pkg::*;

  localparam int unsigned ByteW = Cfg.DataWidth;
  localparam int unsigned LgBus = $clog2(ByteW);
  localparam longint      ByteL = ByteW;

  typedef `TL_AXI_ID_T(Cfg) id_t;
  typedef `TL_AXI_ADDR_T(Cfg) addr_t;
  typedef `TL_AXI_DATA_T(Cfg) data_t;
  typedef `TL_AXI_STRB_T(Cfg) strb_t;
  typedef `TL_AXI_AW_CHAN_T(Cfg) aw_chan_t;
  typedef `TL_AXI_W_CHAN_T(Cfg) w_chan_t;
  typedef `TL_AXI_AR_CHAN_T(Cfg) ar_chan_t;
  typedef `TL_AXI_R_CHAN_T(Cfg) r_chan_t;
  typedef `TL_AXI_B_CHAN_T(Cfg) b_chan_t;

  class txn_t;
    bit          write;
    bit          atop;      // an atomic
    bit          want_r;    // R beats expected: a read, AtomicLoad, Swap or Compare
    bit          want_b;
    aw_chan_t    ax;        // AR in the same fields
    w_chan_t     w[$];
    data_t       r_data[$];
    strb_t       r_mask[$]; // bytes of each R beat to check
    bit          r_err[$];
    bit          b_err;
    longint      lo, hi;    // bytes touched, [lo, hi)
    int unsigned r_got;
    bit          b_got;
  endclass

  logic [7:0]  mem[addr_t];
  txn_t        live[$];          // made, not yet answered in full
  txn_t        ar_q[$], aw_q[$]; // to send
  w_chan_t     w_q[$];
  txn_t        r_wait[id_t][$];  // requests taken, by ID, waiting for R
  txn_t        b_wait[id_t][$];  // ... for B
  int unsigned n_aw_beats;       // W beats owed by the AWs taken
  int unsigned todo;
  bit          want_atop;        // the next transaction is an atomic: it waits for an idle ID

  // Counts, for the testbench.
  int unsigned n_reads, n_writes, n_atops, n_refused, n_err;
  int unsigned n_incr, n_wrap, n_fixed, n_narrow, n_unaligned;
  int unsigned n_same_id; // requests taken while another of their ID and direction is in flight
  int unsigned n_w_first; // cycles with a W beat offered before its AW is taken
  int unsigned n_r_beats, n_w_beats;

  // ------------------------------------------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------------------------------------------

  function automatic bit in_lane(input longint a);
    return (a >= longint'(LaneBase)) && (a < longint'(LaneBase + LaneBytes));
  endfunction

  function automatic logic [7:0] rd(input longint a);
    if (in_lane(a)) return 8'(a % ByteL);
    return mem.exists(addr_t'(a)) ? mem[addr_t'(a)] : 8'h00;
  endfunction

  function automatic void wr(input longint a, input logic [7:0] v);
    if (!in_lane(a)) mem[addr_t'(a)] = v;
  endfunction

  function automatic bit in_err(input longint lo, input longint hi);
    return (ErrBytes != 0) && (lo < longint'(ErrBase + ErrBytes)) && (hi > longint'(ErrBase));
  endfunction

  /// Address of beat `i`.
  function automatic longint beat_addr(input aw_chan_t ax, input int i);
    longint n = 1 << ax.size, a = longint'(ax.addr), c, base;
    case (ax.burst)
      BurstFixed: return a;
      BurstWrap: begin
        c    = n * (ax.len + 1);
        base = a - (a % c);
        return base + ((a - base + i * n) % c);
      end
      default: return (i == 0) ? a : (a - (a % n) + i * n);
    endcase
  endfunction

  /// Byte lanes of a beat at `a`: from `a` to the end of its `2**size` bytes.
  function automatic strb_t lanes(input longint a, input logic [2:0] size);
    strb_t       m = '0;
    int unsigned off = int'(a % ByteL), top = int'((a - (a % (1 << size))) % ByteL) + (1 << size);
    for (int unsigned l = off; l < top; l++) m[l] = 1'b1;
    return m;
  endfunction

  /// The beat's `2**size` bytes are in the error window.
  function automatic bit beat_err(input longint a, input logic [2:0] size);
    longint lo = a - (a % (1 << size));
    return in_err(lo, lo + (1 << size));
  endfunction

  function automatic bit overlaps(input longint lo, input longint hi);
    foreach (live[i]) if ((lo < live[i].hi) && (hi > live[i].lo)) return 1;
    return 0;
  endfunction

  function automatic int unsigned on_id(input id_t id, input int dir); // dir: 0 read, 1 write, 2 any
    int unsigned n = 0;
    foreach (live[i]) if ((live[i].ax.id == id) &&
                          ((dir == 2) || (live[i].write == dir[0]) || live[i].atop)) n++;
    return n;
  endfunction

  function automatic bit atop_on(input id_t id);
    foreach (live[i]) if ((live[i].ax.id == id) && live[i].atop) return 1;
    return 0;
  endfunction

  /// An atomic's result from the old value and the operand, `bytes` wide.
  function automatic logic [63:0] atop_alu(
    input logic [5:0]  atop,
    input logic [63:0] old,
    input logic [63:0] op,
    input int unsigned bytes
  );
    int unsigned top = 8 * bytes - 1;
    longint      so = 0, sp = 0;
    logic [63:0] uo = 0, up = 0;
    for (int unsigned b = 0; b < 64; b++) begin
      so[b] = (b <= top) ? old[b] : old[top];
      sp[b] = (b <= top) ? op[b] : op[top];
      uo[b] = (b <= top) ? old[b] : 1'b0;
      up[b] = (b <= top) ? op[b] : 1'b0;
    end
    if (atop[5:4] == AtopSwapCmp) return op;
    case (axi_atop_op_e'(atop[2:0]))
      AtopAdd: return old + op;
      AtopClr: return old & ~op;
      AtopEor: return old ^ op;
      AtopSet: return old | op;
      AtopSMax: return (so > sp) ? old : op;
      AtopSMin: return (so < sp) ? old : op;
      AtopUMax: return (uo > up) ? old : op;
      default: return (uo < up) ? old : op;
    endcase
  endfunction

  // ------------------------------------------------------------------------------------------------
  // Making transactions
  // ------------------------------------------------------------------------------------------------

  /// Compute the expected responses of `t` from the reference memory, and apply its writes.
  function automatic void expect_txn(input txn_t t);
    int unsigned nb = int'(t.ax.len) + 1;
    t.want_r = !t.write || (t.atop && t.ax.atop[5]);
    t.want_b = t.write;
    t.b_err  = 1'b0;
    if (t.atop) begin
      int unsigned n = 1 << t.ax.size;
      longint      a = longint'(t.ax.addr);
      int unsigned off = int'(a % ByteL);
      logic [63:0] old = '0, op = '0, res;
      bit          arith = (t.ax.atop[5:4] != AtopSwapCmp) &&
                           !(t.ax.atop[2:0] inside {AtopClr, AtopEor, AtopSet});
      bit refused = !Atomics || (t.ax.atop == {AtopSwapCmp, 4'b0001}) || (t.ax.atop[3] && arith);
      bit    err = refused || in_err(a, a + n);
      data_t d = '0;
      for (int unsigned i = 0; i < n; i++) begin
        old[8*i +: 8] = rd(a + i);
        op[8*i +: 8]  = t.w[0].data[8*(off+i) +: 8];
      end
      res = atop_alu(t.ax.atop, old, op, n);
      if (!err) for (int unsigned i = 0; i < n; i++) wr(a + i, res[8*i +: 8]);
      for (int unsigned i = 0; i < n; i++) d[8*(off+i) +: 8] = old[8*i +: 8];
      for (int unsigned i = 0; i < nb; i++) begin
        t.r_data.push_back(d);
        t.r_mask.push_back(err ? '0 : lanes(a, t.ax.size));
        t.r_err.push_back(err);
      end
      t.b_err = err;
      if (refused) n_refused++;
      return;
    end
    for (int unsigned i = 0; i < nb; i++) begin
      longint a = beat_addr(t.ax, i);
      bit     err = beat_err(a, t.ax.size);
      longint base = a - (a % ByteL);
      if (t.write) begin
        if (!err) for (int unsigned l = 0; l < ByteW; l++) begin
          if (t.w[i].strb[l]) wr(base + l, t.w[i].data[8*l +: 8]);
        end
        t.b_err |= err;
      end else begin
        data_t d = '0;
        for (int unsigned l = 0; l < ByteW; l++) d[8*l +: 8] = rd(base + l);
        t.r_data.push_back(d);
        t.r_mask.push_back(err ? '0 : lanes(a, t.ax.size));
        t.r_err.push_back(err);
      end
    end
  endfunction

  /// Queue `t` to be sent.
  function automatic void push(input txn_t t);
    expect_txn(t);
    live.push_back(t);
    if (t.write) begin
      aw_q.push_back(t);
      foreach (t.w[i]) w_q.push_back(t.w[i]);
      if (t.atop) n_atops++;
      else n_writes++;
    end else begin
      ar_q.push_back(t);
      n_reads++;
    end
    if (!t.atop) begin
      case (t.ax.burst)
        BurstFixed: n_fixed++;
        BurstWrap: n_wrap++;
        default: n_incr++;
      endcase
      if (int'(t.ax.size) < LgBus) n_narrow++;
      if (t.ax.addr % (1 << t.ax.size) != 0) n_unaligned++;
    end
    if (t.b_err || ((t.r_err.size() > 0) && t.r_err[0])) n_err++;
  endfunction

  /// A random transaction that touches no bytes of one in flight, or null.
  function automatic txn_t make();
    txn_t   t = new();
    int     kind = want_atop ? 9 : $urandom_range(9);
    longint lo, hi;
    t.ax      = '0;
    t.write   = (kind >= 5);
    t.atop    = (kind == 9);
    t.ax.id   = id_t'($urandom_range(NumIds - 1));
    want_atop = 1'b0;
    if (t.atop) begin
      // AtomicStore, AtomicLoad, AtomicSwap, AtomicCompare, one beat, aligned.
      int unsigned k = $urandom_range(3);
      t.ax.size  = 3'($urandom_range((LgBus < 3) ? LgBus : 3));
      t.ax.addr  = addr_t'($urandom_range(AddrBytes - 1) & ~((1 << t.ax.size) - 1));
      t.ax.burst = BurstIncr;
      case (k)
        0: t.ax.atop = {AtopStore, 1'($urandom_range(7) == 0), 3'($urandom())};
        1: t.ax.atop = {AtopLoad, 1'($urandom_range(7) == 0), 3'($urandom())};
        2: t.ax.atop = {AtopSwapCmp, 4'b0000};
        default: begin
          t.ax.atop = {AtopSwapCmp, 4'b0001};
          if (t.ax.size == 0) t.ax.size = 1;
          t.ax.addr &= ~addr_t'((1 << t.ax.size) - 1);
        end
      endcase
      lo = longint'(t.ax.addr);
      hi = lo + (1 << t.ax.size);
      // An atomic's ID has nothing else in flight.
      for (int unsigned i = 0; i < NumIds; i++) if (on_id(id_t'(i), 2) == 0) t.ax.id = id_t'(i);
      if (on_id(t.ax.id, 2) != 0) begin
        want_atop = 1'b1;
        return null;
      end
    end else begin
      int unsigned burst = $urandom_range(5);
      t.ax.size = 3'((($urandom_range(2) == 0) ? $urandom_range(LgBus) : LgBus));
      if (burst == 0) begin
        t.ax.burst = BurstWrap;
        t.ax.len   = 8'((2 << $urandom_range(3)) - 1);
        t.ax.addr  = addr_t'($urandom_range(AddrBytes - 1) & ~((1 << t.ax.size) - 1));
        lo         = longint'(t.ax.addr) - (longint'(t.ax.addr) % ((t.ax.len + 1) << t.ax.size));
        hi         = lo + ((t.ax.len + 1) << t.ax.size);
      end else if (burst == 1) begin
        t.ax.burst = BurstFixed;
        t.ax.len   = 8'($urandom_range(MaxBeats - 1));
        t.ax.addr  = addr_t'($urandom_range(AddrBytes - 1));
        lo         = longint'(t.ax.addr) - (longint'(t.ax.addr) % (1 << t.ax.size));
        hi         = lo + (1 << t.ax.size);
      end else begin
        longint end_a;
        t.ax.burst = BurstIncr;
        t.ax.len   = 8'($urandom_range(MaxBeats - 1));
        t.ax.addr  = addr_t'($urandom_range(AddrBytes - 1));
        if ($urandom_range(1)) t.ax.addr &= ~addr_t'((1 << t.ax.size) - 1);
        lo    = longint'(t.ax.addr) - (longint'(t.ax.addr) % (1 << t.ax.size));
        end_a = lo + ((t.ax.len + 1) << t.ax.size);
        // Not past the address space or a 4 KiB boundary.
        while ((end_a > longint'(AddrBytes)) || ((lo >> 12) != ((end_a - 1) >> 12))) begin
          t.ax.len--;
          end_a -= (1 << t.ax.size);
        end
        hi = end_a;
      end
      // Not on an ID with an atomic in flight.
      if (atop_on(t.ax.id)) return null;
    end
    if (overlaps(lo, hi)) return null;
    t.lo = lo;
    t.hi = hi;
    if (t.write) begin
      for (int unsigned i = 0; i <= t.ax.len; i++) begin
        w_chan_t w;
        strb_t   m = lanes(beat_addr(t.ax, i), t.ax.size);
        for (int unsigned l = 0; l < ByteW; l++) w.data[8*l +: 8] = 8'($urandom());
        w.strb = t.atop ? m : (($urandom_range(1)) ? m : (m & strb_t'({ByteW/4+1{$urandom()}})));
        w.last = (i == t.ax.len);
        w.user = '0;
        t.w.push_back(w);
      end
    end
    return t;
  endfunction

  // ------------------------------------------------------------------------------------------------
  // Checking responses
  // ------------------------------------------------------------------------------------------------

  function automatic void retire(input txn_t t);
    if ((t.want_r && (t.r_got != t.r_data.size())) || (t.want_b && !t.b_got)) return;
    foreach (live[i]) if (live[i] == t) begin
      live.delete(i);
      return;
    end
  endfunction

  function automatic void take_r(input r_chan_t r);
    txn_t        t;
    int unsigned i;
    strb_t       m;
    n_r_beats++;
    if (!r_wait.exists(r.id) || (r_wait[r.id].size() == 0)) begin
      $error("AXI slave: R beat on ID %0d with no read in flight", r.id);
      return;
    end
    t = r_wait[r.id][0];
    i = t.r_got;
    m = t.r_mask[i];
    if (r.resp != (t.r_err[i] ? RespSlvErr : RespOkay)) begin
      $error(
          "AXI slave: R beat %0d of 0x%0h (ID %0d, burst %0d, len %0d, size %0d, atop 0x%02x) has resp %0d, not %0d",
          i, t.ax.addr, t.ax.id, t.ax.burst, t.ax.len, t.ax.size, t.ax.atop, r.resp,
          t.r_err[i] ? 2 : 0
      );
    end
    for (int unsigned l = 0; l < ByteW; l++) begin
      if (m[l] && (r.data[8*l +: 8] != t.r_data[i][8*l +: 8])) begin
        $error(
            "AXI slave: R beat %0d of 0x%0h (ID %0d, burst %0d, len %0d, size %0d, atop 0x%02x) byte lane %0d is 0x%02x, not 0x%02x",
            i, t.ax.addr, t.ax.id, t.ax.burst, t.ax.len, t.ax.size, t.ax.atop, l, r.data[8*l +: 8],
            t.r_data[i][8*l +: 8]
        );
        break;
      end
    end
    if (r.last != (i + 1 == t.r_data.size())) begin
      $error("AXI slave: R beat %0d of %0d (ID %0d) has last %0b", i, t.r_data.size(), r.id,
             r.last);
    end
    t.r_got++;
    if (t.r_got == t.r_data.size()) begin
      void'(r_wait[r.id].pop_front());
      retire(t);
    end
  endfunction

  function automatic void take_b(input b_chan_t b);
    txn_t t;
    if (!b_wait.exists(b.id) || (b_wait[b.id].size() == 0)) begin
      $error("AXI slave: B on ID %0d with no write in flight", b.id);
      return;
    end
    t = b_wait[b.id].pop_front();
    if (b.resp != (t.b_err ? RespSlvErr : RespOkay)) begin
      $error(
          "AXI slave: B of 0x%0h (ID %0d, burst %0d, len %0d, size %0d, atop 0x%02x) has resp %0d, not %0d",
          t.ax.addr, t.ax.id, t.ax.burst, t.ax.len, t.ax.size, t.ax.atop, b.resp, t.b_err ? 2 : 0
      );
    end
    t.b_got = 1'b1;
    retire(t);
  endfunction

  // ------------------------------------------------------------------------------------------------
  // Handshakes, once per cycle
  // ------------------------------------------------------------------------------------------------

  function automatic logic stall();
    return !ideal_i && (MaxStall != 0) && ($urandom_range(MaxStall) != 0);
  endfunction

  function automatic ar_chan_t to_ar(input aw_chan_t ax);
    ar_chan_t ar;
    ar.id     = ax.id;
    ar.addr   = ax.addr;
    ar.len    = ax.len;
    ar.size   = ax.size;
    ar.burst  = ax.burst;
    ar.lock   = ax.lock;
    ar.cache  = ax.cache;
    ar.prot   = ax.prot;
    ar.qos    = ax.qos;
    ar.region = ax.region;
    ar.user   = ax.user;
    return ar;
  endfunction

  logic    r_held, b_held; // the slave's last offer that was not taken, to check that it holds
  r_chan_t r_last;
  b_chan_t b_last;

  // Only this process sends and checks; `run` and `push` only queue.
  initial forever @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      req_o  <= '0;
      r_held <= 1'b0;
      b_held <= 1'b0;
    end else begin
      if (r_held &&
          !(rsp_i.r_valid &&
            (rsp_i.r == r_last))) $error("AXI slave: R dropped or changed before it was taken");
      if (b_held &&
          !(rsp_i.b_valid &&
            (rsp_i.b == b_last))) $error("AXI slave: B dropped or changed before it was taken");
      r_held <= rsp_i.r_valid && !req_o.r_ready;
      b_held <= rsp_i.b_valid && !req_o.b_ready;
      r_last <= rsp_i.r;
      b_last <= rsp_i.b;

      // Handshakes in this cycle.
      if (req_o.ar_valid && rsp_i.ar_ready) begin
        automatic txn_t t = ar_q.pop_front();
        if (r_wait.exists(t.ax.id) && (r_wait[t.ax.id].size() != 0)) n_same_id++;
        r_wait[t.ax.id].push_back(t);
      end
      if (req_o.aw_valid && rsp_i.aw_ready) begin
        automatic txn_t t = aw_q.pop_front();
        if (b_wait.exists(t.ax.id) && (b_wait[t.ax.id].size() != 0)) n_same_id++;
        if (t.want_r) r_wait[t.ax.id].push_back(t);
        b_wait[t.ax.id].push_back(t);
        n_aw_beats += t.ax.len + 1;
      end
      if (req_o.w_valid && rsp_i.w_ready) begin
        void'(w_q.pop_front());
        n_w_beats++;
      end
      if (req_o.w_valid && (n_w_beats >= n_aw_beats)) n_w_first++;
      if (rsp_i.r_valid && req_o.r_ready) take_r(rsp_i.r);
      if (rsp_i.b_valid && req_o.b_ready) take_b(rsp_i.b);

      // New transactions.
      if ((todo != 0) && (live.size() < MaxTxn)) begin
        automatic txn_t t = make();
        if (t != null) begin
          push(t);
          todo--;
        end
      end

      // Offers for the next cycle; an offer not taken stays.
      if (!req_o.ar_valid || rsp_i.ar_ready) begin
        req_o.ar_valid <= 1'b0;
        if ((ar_q.size() != 0) && !stall()) begin
          req_o.ar_valid <= 1'b1;
          req_o.ar       <= to_ar(ar_q[0].ax);
        end
      end
      if (!req_o.aw_valid || rsp_i.aw_ready) begin
        req_o.aw_valid <= 1'b0;
        if ((aw_q.size() != 0) && !stall()) begin
          req_o.aw_valid <= 1'b1;
          req_o.aw       <= aw_q[0].ax;
        end
      end
      if (!req_o.w_valid || rsp_i.w_ready) begin
        req_o.w_valid <= 1'b0;
        if ((w_q.size() != 0) && !stall()) begin
          req_o.w_valid <= 1'b1;
          req_o.w       <= w_q[0];
        end
      end
      req_o.r_ready <= !stall();
      req_o.b_ready <= !stall();
    end
  end

  /// Queue an INCR read or write of `len + 1` beats of `2**size` bytes from `addr`, full strobes.
  function automatic void push_incr(
    input bit         write,
    input id_t        id,
    input addr_t      addr,
    input logic [7:0] len,
    input logic [2:0] size
  );
    txn_t t = new();
    t.ax       = '0;
    t.write    = write;
    t.ax.id    = id;
    t.ax.addr  = addr;
    t.ax.len   = len;
    t.ax.size  = size;
    t.ax.burst = BurstIncr;
    t.lo       = longint'(addr);
    t.hi       = addr + ((len + 1) << size);
    if (write) begin
      for (int unsigned i = 0; i <= len; i++) begin
        w_chan_t w = '0;
        for (int unsigned l = 0; l < ByteW; l++) w.data[8*l +: 8] = 8'($urandom());
        w.strb = lanes(beat_addr(t.ax, i), size);
        w.last = (i == len);
        t.w.push_back(w);
      end
    end
    push(t);
  endfunction

  /// Wait until every transaction is answered.
  task automatic drain();
    wait (live.size() == 0);
  endtask

  /// Run `n` random transactions; returns once all are answered.
  task automatic run(input int unsigned n);
    todo = n;
    wait ((todo == 0) && (live.size() == 0));
  endtask

endmodule
