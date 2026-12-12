// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// AXI4 memory slave for tb_tl_to_axi. Executes INCR reads and writes, and AtomicLoad, AtomicStore
// and AtomicSwap as `pulp-platform/axi`'s `axi_pkg` encodes them. Unwritten bytes read 0, as in
// `tl_sim_mem`. Requests are taken and responses offered with random stalls up to `MaxStall`
// cycles, none while `ideal_i` is high; W may come before its AW. Responses of one ID come in
// order. With `OutOfOrder`, those of different IDs come in random order, and the R beats of
// different IDs interleave, as AXI4 allows. Accesses that touch [`ErrBase`, `ErrBase + ErrBytes`)
// have no effect and get SLVERR on every beat.
//
// It also checks the master: valid and payload held until ready, `last` on exactly the last W
// beat, strobes only on the beat's bytes, atomics one little-endian beat, and an atomic's ID with
// nothing else in flight. Each failed check is an `$error`.

`include "tilelink/axi_typedef.svh"

module axi_mem_model #(
  parameter  tl_axi_pkg::axi_cfg_t Cfg      = tl_axi_pkg::AxiDefaultCfg,
  parameter  int unsigned          MaxStall = 0,
  parameter  bit OutOfOrder = 1'b0,
  parameter  longint unsigned ErrBase  = 0,
  parameter  longint unsigned ErrBytes = 0,
  localparam type             req_t    = `TL_AXI_REQ_T(Cfg),
  localparam type             rsp_t    = `TL_AXI_RSP_T(Cfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic ideal_i,
  input  req_t req_i,
  output rsp_t rsp_o
);
  localparam int unsigned ByteW = Cfg.DataWidth;

  typedef `TL_AXI_ID_T(Cfg) id_t;
  typedef `TL_AXI_ADDR_T(Cfg) addr_t;
  typedef `TL_AXI_DATA_T(Cfg) data_t;
  typedef `TL_AXI_AW_CHAN_T(Cfg) aw_chan_t;
  typedef `TL_AXI_W_CHAN_T(Cfg) w_chan_t;
  typedef `TL_AXI_AR_CHAN_T(Cfg) ar_chan_t;

  // A response to send: the R beats of a read or an atomic, or the B of a write or an atomic.
  class rsp_item;
    id_t         id;
    data_t       data[$];
    logic [1:0]  resp;
    bit          atop;     // an atomic's R
    int unsigned sent = 0; // beats sent
  endclass

  logic [7:0] mem[addr_t];

  aw_chan_t    aw_q[$];
  w_chan_t     w_q[$];
  rsp_item     r_pool[$], b_pool[$];
  rsp_item     r_off;         // the item whose R beat is on offer
  int unsigned busy[id_t];    // responses in flight per ID, R and B counted apart
  bit          atop_on[id_t]; // the ID has an atomic in flight

  // Counts, for the testbench.
  int unsigned n_reads, n_writes, n_atops, n_errors;
  int unsigned n_w_first;   // W beats taken before their AW
  int unsigned n_reordered; // responses sent before an older one
  int unsigned n_atop_mid;  // atomic R beats sent in the middle of another R burst
  int unsigned n_same_id;   // requests on an ID with a transaction in flight

  // ------------------------------------------------------------------------------------------------
  // Helpers
  // ------------------------------------------------------------------------------------------------

  function automatic logic [7:0] rd(input addr_t a);
    return mem.exists(a) ? mem[a] : 8'h00;
  endfunction

  function automatic bit in_err(input addr_t a, input int unsigned bytes);
    return (ErrBytes != 0) && (longint'(a) < ErrBase + ErrBytes) && (longint'(a) + bytes > ErrBase);
  endfunction

  /// Address of beat `i` of an INCR burst from the aligned `addr`.
  function automatic addr_t beat_addr(input addr_t addr, input logic [2:0] size, input int i);
    return addr + addr_t'(i << size);
  endfunction

  function automatic void take_id(input id_t id, input bit atop);
    bit inflight = busy.exists(id) && (busy[id] != 0);
    if (atop && inflight) $error("AXI master: atomic on ID %0d, which has a transaction in flight",
                                 id);
    if (atop_on.exists(id) &&
        atop_on[id]) $error("AXI master: ID %0d reused while its atomic is in flight", id);
    if (inflight) n_same_id++;
    busy[id] = busy.exists(id) ? busy[id] + 1 : 1;
    if (atop) atop_on[id] = 1'b1;
  endfunction

  function automatic void free_id(input id_t id);
    busy[id]--;
    if (busy[id] == 0) atop_on[id] = 1'b0;
  endfunction

  /// Another item of `pool` than `it` has sent part of its beats.
  function automatic bit mid_burst(ref rsp_item pool[$], input rsp_item it);
    foreach (pool[i]) if ((pool[i] != it) && (pool[i].sent != 0)) return 1;
    return 0;
  endfunction

  /// Strobes outside the bytes of a beat at `a` of `2**size` bytes.
  function automatic bit strb_outside(
    input addr_t            a,
    input logic [2:0]       size,
    input logic [ByteW-1:0] strb
  );
    int unsigned off = a % ByteW;
    for (int unsigned l = 0; l < ByteW; l++) if (strb[l] &&
                                                 ((l < off) || (l >= off + (1 << size)))) return 1;
    return 0;
  endfunction

  /// Index of an item to send from `pool`: the oldest, or with `OutOfOrder` a random one that has
  /// no older item of its ID; -1 for none.
  function automatic int pick(ref rsp_item pool[$]);
    int cand[$];
    if (pool.size() == 0) return -1;
    if (!OutOfOrder) return 0;
    foreach (pool[i]) begin
      bit older = 0;
      for (int j = 0; j < i; j++) if (pool[j].id == pool[i].id) older = 1;
      if (!older) cand.push_back(i);
    end
    return cand[$urandom_range(cand.size()-1)];
  endfunction

  function automatic int index_of(ref rsp_item pool[$], input rsp_item it);
    foreach (pool[i]) if (pool[i] == it) return i;
    return -1;
  endfunction

  /// An atomic's result from the old and the new operand, `bytes` wide.
  function automatic logic [63:0] atop_alu(
    input logic [5:0]  atop,
    input logic [63:0] old,
    input logic [63:0] op,
    input int unsigned bytes
  );
    int unsigned top = 8 * bytes - 1;
    longint      so = 0, sp = 0;
    for (int unsigned b = 0; b < 64; b++) begin
      so[b] = (b <= top) ? old[b] : old[top];
      sp[b] = (b <= top) ? op[b] : op[top];
    end
    if (atop[5:4] == axi_pkg::ATOP_ATOMICSWAP[5:4]) return op;
    case (atop[2:0])
      axi_pkg::ATOP_ADD: return old + op;
      axi_pkg::ATOP_CLR: return old & ~op;
      axi_pkg::ATOP_EOR: return old ^ op;
      axi_pkg::ATOP_SET: return old | op;
      axi_pkg::ATOP_SMAX: return (so > sp) ? old : op;
      axi_pkg::ATOP_SMIN: return (so < sp) ? old : op;
      axi_pkg::ATOP_UMAX: return (old > op) ? old : op;
      default: return (old < op) ? old : op; // ATOP_UMIN
    endcase
  endfunction

  // ------------------------------------------------------------------------------------------------
  // Requests
  // ------------------------------------------------------------------------------------------------

  /// Execute a read: R beats with the data now in memory, random on the other bytes.
  function automatic void do_read(input ar_chan_t ar);
    rsp_item it = new();
    bit      err = in_err(ar.addr, (ar.len + 1) << ar.size);
    it.id   = ar.id;
    it.resp = err ? axi_pkg::RESP_SLVERR : axi_pkg::RESP_OKAY;
    for (int i = 0; i <= ar.len; i++) begin
      addr_t       a = beat_addr(ar.addr, ar.size, i);
      addr_t       base = a & ~addr_t'(ByteW - 1);
      int unsigned off = a % ByteW;
      data_t       d;
      for (int unsigned l = 0; l < ByteW; l++) begin
        d[8*l +: 8] = 8'($urandom());
        if (!err && (l >= off) && (l < off + (1 << ar.size))) d[8*l +: 8] = rd(base + l);
      end
      it.data.push_back(d);
    end
    if (ar.burst != axi_pkg::BURST_INCR) $error("AXI master: AR burst %0d is not INCR", ar.burst);
    take_id(ar.id, 1'b0);
    r_pool.push_back(it);
    n_reads++;
    if (err) n_errors++;
  endfunction

  /// Execute a write or an atomic once all its W beats are in.
  function automatic void do_write(input aw_chan_t aw);
    rsp_item b = new();
    bit      atop = (aw.atop[5:4] != axi_pkg::ATOP_NONE);
    bit      err = in_err(aw.addr, (aw.len + 1) << aw.size);
    w_chan_t w[$];
    for (int i = 0; i <= aw.len; i++) w.push_back(w_q.pop_front());
    foreach (w[i]) begin
      if (w[i].last != (i == aw.len)) $error("AXI master: W beat %0d of %0d has last %0b", i,
                                             aw.len + 1, w[i].last);
      if (strb_outside(beat_addr(aw.addr, aw.size, i), aw.size,
                       w[i].strb)) $error("AXI master: W beat %0d strobes bytes outside the beat",
                                          i);
    end
    if (aw.burst != axi_pkg::BURST_INCR) $error("AXI master: AW burst %0d is not INCR", aw.burst);
    b.id   = aw.id;
    b.resp = err ? axi_pkg::RESP_SLVERR : axi_pkg::RESP_OKAY;
    take_id(aw.id, atop);

    if (!atop) begin
      if (!err) foreach (w[i]) begin
        addr_t a = beat_addr(aw.addr, aw.size, i) & ~addr_t'(ByteW - 1);
        for (int unsigned l = 0; l < ByteW; l++) if (w[i].strb[l]) mem[a+l] = w[i].data[8*l +: 8];
      end
      n_writes++;
    end else begin
      addr_t       base = aw.addr & ~addr_t'(ByteW - 1);
      int unsigned off = aw.addr % ByteW;
      int unsigned n = 1 << aw.size;
      logic [63:0] old = '0, op = '0, res;
      rsp_item     r = new();
      if ((aw.len != 0) ||
          (aw.size > 3) ||
          aw.atop[3] ||
          (aw.atop == axi_pkg::ATOP_ATOMICCMP)) begin
        $error("AXI master: atomic 0x%02x of %0d beats, size %0d is not supported", aw.atop,
               aw.len + 1, aw.size);
      end
      for (int unsigned i = 0; i < n; i++) begin
        old[8*i +: 8] = rd(base + off + i);
        op[8*i +: 8]  = w[0].data[8*(off+i) +: 8];
      end
      res = atop_alu(aw.atop, old, op, n);
      if (!err) for (int unsigned i = 0; i < n; i++) mem[base+off+i] = res[8*i +: 8];
      // AtomicLoad and AtomicSwap answer on R too, with the old value.
      if (aw.atop[5:4] != axi_pkg::ATOP_ATOMICSTORE) begin
        data_t d;
        for (int unsigned l = 0; l < ByteW; l++) d[8*l +: 8] = 8'($urandom());
        if (!err) for (int unsigned i = 0; i < n; i++) d[8*(off+i) +: 8] = old[8*i +: 8];
        r.id   = aw.id;
        r.resp = b.resp;
        r.data.push_back(d);
        r.atop = 1'b1;
        busy[aw.id]++; // its R and its B are each freed once sent
        r_pool.push_back(r);
      end
      n_atops++;
    end
    if (err) n_errors++;
    b_pool.push_back(b);
  endfunction

  // ------------------------------------------------------------------------------------------------
  // Handshakes, once per cycle
  // ------------------------------------------------------------------------------------------------

  // The master's last offer that was not taken, to check that it holds.
  logic     aw_held, w_held, ar_held;
  aw_chan_t aw_last;
  w_chan_t  w_last;
  ar_chan_t ar_last;

  function automatic logic stall();
    return !ideal_i && (MaxStall != 0) && ($urandom_range(MaxStall) != 0);
  endfunction

  // Only this process reads and writes the state above.
  initial forever @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rsp_o   <= '0;
      aw_held <= 1'b0;
      w_held  <= 1'b0;
      ar_held <= 1'b0;
      r_off = null;
    end else begin
      automatic int          b_idx;
      automatic int unsigned w_need = 0;
      // The master holds what it offered until it is taken.
      if (aw_held &&
          !(req_i.aw_valid &&
            (req_i.aw == aw_last))) $error("AXI master: AW dropped or changed before it was taken");
      if (w_held &&
          !(req_i.w_valid &&
            (req_i.w == w_last))) $error("AXI master: W dropped or changed before it was taken");
      if (ar_held &&
          !(req_i.ar_valid &&
            (req_i.ar == ar_last))) $error("AXI master: AR dropped or changed before it was taken");
      aw_held <= req_i.aw_valid && !rsp_o.aw_ready;
      w_held  <= req_i.w_valid && !rsp_o.w_ready;
      ar_held <= req_i.ar_valid && !rsp_o.ar_ready;
      aw_last <= req_i.aw;
      w_last  <= req_i.w;
      ar_last <= req_i.ar;

      // Requests.
      if (req_i.ar_valid && rsp_o.ar_ready) do_read(req_i.ar);
      if (req_i.aw_valid && rsp_o.aw_ready) aw_q.push_back(req_i.aw);
      if (req_i.w_valid && rsp_o.w_ready) begin
        w_q.push_back(req_i.w);
        foreach (aw_q[i]) w_need += aw_q[i].len + 1;
        if (w_q.size() > w_need) n_w_first++;
      end
      while ((aw_q.size() != 0) && (w_q.size() > int'(aw_q[0].len))) do_write(aw_q.pop_front());

      // Responses taken.
      if (rsp_o.r_valid && req_i.r_ready) begin
        if (r_off.atop && mid_burst(r_pool, r_off)) n_atop_mid++;
        void'(r_off.data.pop_front());
        r_off.sent++;
        if (r_off.data.size() == 0) begin
          automatic int i = index_of(r_pool, r_off);
          if (i != 0) n_reordered++;
          r_pool.delete(i);
          free_id(r_off.id);
        end
      end
      if (rsp_o.b_valid && req_i.b_ready) begin
        automatic int i = -1;
        foreach (b_pool[k]) if ((i < 0) && (b_pool[k].id == rsp_o.b.id)) i = k;
        if (i != 0) n_reordered++;
        free_id(b_pool[i].id);
        b_pool.delete(i);
      end

      // Offers for the next cycle; an offer not taken stays.
      if (!rsp_o.r_valid || req_i.r_ready) begin
        automatic int i = pick(r_pool);
        rsp_o.r_valid <= 1'b0;
        r_off = (i >= 0) ? r_pool[i] : null;
        if ((r_off != null) && !stall()) begin
          rsp_o.r_valid <= 1'b1;
          rsp_o.r.id    <= r_off.id;
          rsp_o.r.data  <= r_off.data[0];
          rsp_o.r.resp  <= tl_axi_pkg::axi_resp_e'(r_off.resp);
          rsp_o.r.last  <= (r_off.data.size() == 1);
        end
      end
      if (!rsp_o.b_valid || req_i.b_ready) begin
        rsp_o.b_valid <= 1'b0;
        b_idx = pick(b_pool);
        if ((b_idx >= 0) && !stall()) begin
          rsp_o.b_valid <= 1'b1;
          rsp_o.b.id    <= b_pool[b_idx].id;
          rsp_o.b.resp  <= tl_axi_pkg::axi_resp_e'(b_pool[b_idx].resp);
        end
      end
      rsp_o.aw_ready <= !stall();
      rsp_o.w_ready  <= !stall();
      rsp_o.ar_ready <= !stall();
    end
  end

endmodule
