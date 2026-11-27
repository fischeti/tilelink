// TileLink fragmenter: splits each Get, Put and Intent larger than `MaxSize` (log2 bytes) into
// aligned fragments of `MaxSize`, and merges their responses into one. The manager port's config is
// `tl_pkg::tl_fragmenter_cfg(Cfg, MaxSize)`. Smaller messages pass through unchanged.
//
// Fragments keep the request's source, so only one is in flight at a time: each starts once the
// previous one is answered. A large message also waits until every earlier request is answered,
// so no other response can land between its fragments' responses. Fragment `k` of a message at
// `address` goes to `address + k * 2**MaxSize`.
//
// Responses: a Get's fragments send their data beats on as one burst of the original size. A Put's
// or Intent's acks are merged: only the last fragment's goes on, denied if any fragment was. A Get
// is denied if its first fragment is; a later denied fragment marks its beats corrupt.
//
// Atomics are never split and must fit `MaxSize`. `MaxSize` is at least one bus word and at most
// `Cfg.MaxSize`; equal to `Cfg.MaxSize`, the fragmenter is wires.

`include "tilelink/typedef.svh"
`include "chlotzli/registers.svh"

module tl_fragmenter #(
  parameter  tl_pkg::tl_cfg_t Cfg       = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     MaxSize   = 2,
  localparam tl_pkg::tl_cfg_t MstCfg    = tl_pkg::tl_fragmenter_cfg(Cfg, MaxSize),
  localparam type             slv_req_t = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type             mst_req_t = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t = `TL_RSP_T(MstCfg)
) (
  input  logic     clk_i,
  input  logic     rst_ni,
  /// Subordinate port, facing the master.
  input  slv_req_t slv_req_i,
  output slv_rsp_t slv_rsp_o,
  /// Manager port, facing the slave. Messages are at most `MaxSize`.
  output mst_req_t mst_req_o,
  input  mst_rsp_t mst_rsp_i
);
  import tl_pkg::*;
  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)

  localparam int unsigned LgBus = $clog2(Cfg.DataWidth);

  if ((MaxSize < LgBus) || (MaxSize > Cfg.MaxSize)) begin : gen_cfg_err
    $error("tl_fragmenter: MaxSize must be between log2(DataWidth) and Cfg.MaxSize");
  end

  if (MaxSize >= Cfg.MaxSize) begin : gen_wires
    // Nothing is larger than `MaxSize`.
    always_comb begin
      mst_req_o.a.opcode  = slv_req_i.a.opcode;
      mst_req_o.a.param   = slv_req_i.a.param;
      mst_req_o.a.size    = slv_req_i.a.size;
      mst_req_o.a.source  = slv_req_i.a.source;
      mst_req_o.a.address = slv_req_i.a.address;
      mst_req_o.a.mask    = slv_req_i.a.mask;
      mst_req_o.a.data    = slv_req_i.a.data;
      mst_req_o.a.corrupt = slv_req_i.a.corrupt;
      mst_req_o.a_valid   = slv_req_i.a_valid;
      mst_req_o.d_ready   = slv_req_i.d_ready;
    end
    always_comb begin
      slv_rsp_o.a_ready   = mst_rsp_i.a_ready;
      slv_rsp_o.d.opcode  = mst_rsp_i.d.opcode;
      slv_rsp_o.d.param   = mst_rsp_i.d.param;
      slv_rsp_o.d.size    = mst_rsp_i.d.size;
      slv_rsp_o.d.source  = mst_rsp_i.d.source;
      slv_rsp_o.d.sink    = mst_rsp_i.d.sink;
      slv_rsp_o.d.denied  = mst_rsp_i.d.denied;
      slv_rsp_o.d.data    = mst_rsp_i.d.data;
      slv_rsp_o.d.corrupt = mst_rsp_i.d.corrupt;
      slv_rsp_o.d_valid   = mst_rsp_i.d_valid;
    end
  end else begin : gen_fragment
    localparam int unsigned FragBeats = 2 ** (MaxSize - LgBus); // data beats per fragment
    localparam int unsigned FragW     = Cfg.MaxSize - MaxSize;  // log2 of the most fragments
    localparam int unsigned BeatW     = (MaxSize > LgBus) ? (MaxSize - LgBus) : 1;
    localparam int unsigned NumSrc    = 2 ** Cfg.MstWidth;

    typedef logic [FragW-1:0] frag_t;
    typedef logic [BeatW-1:0] beat_t;
    typedef logic [$clog2(NumSrc+1)-1:0] outst_t;
    typedef logic [tl_beat_cnt_width(MstCfg)-1:0] cnt_t;

    // Control fields of the message being split.
    typedef struct packed {
      a_opcode_e  op;
      logic [2:0] param;
      size_t      size;
      source_t    source;
      addr_t      address;
    } hdr_t;

    function automatic logic splits(input a_opcode_e op, input size_t size);
      return (int'(size) > MaxSize) && (op != ArithmeticData) && (op != LogicalData);
    endfunction

    // ----------------------------------------------------------------------------------------------
    // State
    // ----------------------------------------------------------------------------------------------

    logic   frag_d, frag_q;     // a message is being split
    hdr_t   hdr_d, hdr_q;
    frag_t  a_frag_d, a_frag_q; // fragment on A
    beat_t  a_beat_d, a_beat_q; // its beat
    logic   a_done_d, a_done_q; // all fragments sent
    frag_t  d_frag_d, d_frag_q; // fragment whose response is on D
    logic   d_done_d, d_done_q; // all responses taken
    logic   deny_d, deny_q;     // Get: first fragment denied. Put, Intent: any denied.
    outst_t outst_d, outst_q;   // requests on the manager port not answered yet
    cnt_t   d_cnt_d, d_cnt_q;   // beats of the manager port's D message so far

    // ----------------------------------------------------------------------------------------------
    // Which message is on A
    // ----------------------------------------------------------------------------------------------

    logic  up_busy, up_hs, mst_busy, mst_a_hs, mst_d_hs;
    logic  start, split, d_split, is_put, is_get, go;
    logic  d_last, deny_out, merge;
    hdr_t  hdr;
    frag_t last_frag;
    beat_t last_beat;
    addr_t offset;

    assign up_hs    = slv_req_i.a_valid && slv_rsp_o.a_ready;
    assign mst_a_hs = mst_req_o.a_valid && mst_rsp_i.a_ready;
    assign mst_d_hs = mst_rsp_i.d_valid && mst_req_o.d_ready;

    // A new message to split is on offer; `split`: one is under way or on offer. D carries its
    // responses only once its first fragment may go: until then, earlier requests are answered.
    assign start   = !frag_q &&
                     slv_req_i.a_valid &&
                     !up_busy &&
                     splits(slv_req_i.a.opcode, slv_req_i.a.size);
    assign split   = frag_q || start;
    assign d_split = frag_q || (start && go);

    assign hdr    = frag_q ? hdr_q :
                    '{
                        op:      slv_req_i.a.opcode,
                        param:   slv_req_i.a.param,
                        size:    slv_req_i.a.size,
                        source:  slv_req_i.a.source,
                        address: slv_req_i.a.address
                    };
    assign is_put = a_opcode_has_data(hdr.op);
    assign is_get = (hdr.op == Get);

    // log2 of the message's fragments. Sizes above `Cfg.MaxSize` are illegal; clamp them so the
    // shift stays in range.
    int unsigned lg_frags;
    assign lg_frags  = ((int'(hdr.size) > Cfg.MaxSize) ? Cfg.MaxSize : int'(hdr.size)) - MaxSize;
    assign last_frag = frag_t'((1 << lg_frags) - 1);
    assign last_beat = is_put ? beat_t'(FragBeats - 1) : '0;
    assign offset    = addr_t'(a_frag_q) << MaxSize;

    // A fragment starts once nothing is in flight: the previous fragment, or any earlier request.
    assign go = (a_beat_q != '0) || (outst_q == '0);

    tl_burst_lock #(
      .Cfg  (Cfg),
      .sel_t(logic)
    ) i_up_lock (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .hs_i      (up_hs),
      .has_data_i(a_opcode_has_data(slv_req_i.a.opcode)),
      .size_i    (slv_req_i.a.size),
      .sel_i     (1'b0),
      .busy_o    (up_busy),
      .sel_o     ()
    );

    tl_burst_lock #(
      .Cfg  (MstCfg),
      .sel_t(logic)
    ) i_mst_lock (
      .clk_i     (clk_i),
      .rst_ni    (rst_ni),
      .hs_i      (mst_a_hs),
      .has_data_i(a_opcode_has_data(mst_req_o.a.opcode)),
      .size_i    (mst_req_o.a.size),
      .sel_i     (1'b0),
      .busy_o    (mst_busy),
      .sel_o     ()
    );

    // ----------------------------------------------------------------------------------------------
    // A
    // ----------------------------------------------------------------------------------------------

    always_comb begin
      mst_req_o.a       = slv_req_i.a;
      mst_req_o.a_valid = slv_req_i.a_valid;
      slv_rsp_o.a_ready = mst_rsp_i.a_ready;
      if (split) begin
        mst_req_o.a.size    = size_t'(MaxSize);
        mst_req_o.a.address = hdr.address + offset;
        // Once all fragments are sent, the last is unanswered, so `go` holds A until the end.
        if (is_put || start) begin
          // A Put's beats, or a Get's or Intent's first fragment, come from the master.
          mst_req_o.a_valid = slv_req_i.a_valid && go;
          slv_rsp_o.a_ready = mst_rsp_i.a_ready && go;
        end else begin
          // A Get's or Intent's later fragments come from the stored request.
          mst_req_o.a.opcode  = hdr_q.op;
          mst_req_o.a.param   = hdr_q.param;
          mst_req_o.a.source  = hdr_q.source;
          mst_req_o.a.mask    = '1;
          mst_req_o.a.data    = '0;
          mst_req_o.a.corrupt = 1'b0;
          mst_req_o.a_valid   = go;
          slv_rsp_o.a_ready   = 1'b0;
        end
      end
      // A Put's or Intent's acks before the last fragment's are taken here.
      mst_req_o.d_ready = slv_req_i.d_ready || merge;
    end

    // ----------------------------------------------------------------------------------------------
    // D
    // ----------------------------------------------------------------------------------------------

    assign d_last   = (d_cnt_q ==
                       cnt_t'(tl_msg_beats(MstCfg, d_opcode_has_data(mst_rsp_i.d.opcode),
                                           int'(mst_rsp_i.d.size)) -
                              1));
    assign merge    = d_split && !is_get && (d_frag_q != last_frag);
    assign deny_out = is_get ? ((d_frag_q == '0) ? mst_rsp_i.d.denied : deny_q) :
                      (deny_q || mst_rsp_i.d.denied);

    always_comb begin
      slv_rsp_o.d.opcode  = mst_rsp_i.d.opcode;
      slv_rsp_o.d.param   = mst_rsp_i.d.param;
      slv_rsp_o.d.size    = mst_rsp_i.d.size;
      slv_rsp_o.d.source  = mst_rsp_i.d.source;
      slv_rsp_o.d.sink    = mst_rsp_i.d.sink;
      slv_rsp_o.d.denied  = mst_rsp_i.d.denied;
      slv_rsp_o.d.data    = mst_rsp_i.d.data;
      slv_rsp_o.d.corrupt = mst_rsp_i.d.corrupt;
      slv_rsp_o.d_valid   = mst_rsp_i.d_valid;
      if (d_split) begin
        slv_rsp_o.d.size    = hdr.size;
        slv_rsp_o.d.denied  = deny_out;
        // A denied data beat must be corrupt (§4.4); an ack carries no `corrupt`.
        slv_rsp_o.d.corrupt = d_opcode_has_data(mst_rsp_i.d.opcode) &&
                              (mst_rsp_i.d.corrupt || mst_rsp_i.d.denied || deny_out);
        if (merge) slv_rsp_o.d_valid = 1'b0;
      end
    end

    // ----------------------------------------------------------------------------------------------
    // Counters
    // ----------------------------------------------------------------------------------------------

    always_comb begin
      frag_d   = frag_q;
      hdr_d    = hdr_q;
      a_frag_d = a_frag_q;
      a_beat_d = a_beat_q;
      a_done_d = a_done_q;
      d_frag_d = d_frag_q;
      d_done_d = d_done_q;
      deny_d   = deny_q;

      if (start && mst_a_hs) begin
        frag_d = 1'b1;
        hdr_d  = hdr;
      end
      if (split && mst_a_hs) begin
        if (a_beat_q == last_beat) begin
          a_beat_d = '0;
          if (a_frag_q == last_frag) a_done_d = 1'b1;
          else a_frag_d = a_frag_q + 1;
        end else begin
          a_beat_d = a_beat_q + 1;
        end
      end
      if (d_split && mst_d_hs) begin
        if (is_get) begin
          if ((d_frag_q == '0) && (d_cnt_q == '0)) deny_d = mst_rsp_i.d.denied;
        end else begin
          deny_d = deny_q || mst_rsp_i.d.denied;
        end
        if (d_last) begin
          if (d_frag_q == last_frag) d_done_d = 1'b1;
          else d_frag_d = d_frag_q + 1;
        end
      end
      // Done once all fragments are sent and answered, in either order.
      if (a_done_d && d_done_d) begin
        frag_d   = 1'b0;
        a_frag_d = '0;
        a_done_d = 1'b0;
        d_frag_d = '0;
        d_done_d = 1'b0;
        deny_d   = 1'b0;
      end
    end

    always_comb begin
      outst_d = outst_q;
      if (mst_a_hs && !mst_busy) outst_d = outst_d + 1;
      if (mst_d_hs && d_last) outst_d = outst_d - 1;
    end

    always_comb begin
      d_cnt_d = d_cnt_q;
      if (mst_d_hs) d_cnt_d = d_last ? '0 : d_cnt_q + 1;
    end

    `CHL_FF(frag_q, frag_d, 1'b0)
    `CHL_FF(hdr_q, hdr_d, '0)
    `CHL_FF(a_frag_q, a_frag_d, '0)
    `CHL_FF(a_beat_q, a_beat_d, '0)
    `CHL_FF(a_done_q, a_done_d, 1'b0)
    `CHL_FF(d_frag_q, d_frag_d, '0)
    `CHL_FF(d_done_q, d_done_d, 1'b0)
    `CHL_FF(deny_q, deny_d, 1'b0)
    `CHL_FF(outst_q, outst_d, '0)
    `CHL_FF(d_cnt_q, d_cnt_d, '0)
  end

endmodule
