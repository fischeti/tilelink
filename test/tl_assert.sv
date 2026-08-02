// TileLink protocol-compliance checker for TL-UL and TL-UH (single- and multi-beat). Struct-ported
// so it can be `bind`-ed onto a struct-ported DUT and observe the A and D channels; runs on Verilator
// with `--assert`. TL-C (B/C/E channels) is out of scope.
//
// Handshake semantics (spec 1.9.3 §4.1): unlike AXI, a sender may deassert `valid` before a handshake
// and may change a beat that was not accepted, so there is no "hold stable until ready" rule for
// single beats. The one stability rule is that the control signals of a burst already in progress
// stay constant until it completes (`a_burst_const` / `d_burst_const`); data, corrupt and a
// PutPartialData mask may still vary from beat to beat.

`include "tilelink/typedef.svh"

module tl_assert #(
  parameter  tl_pkg::tl_cfg_t   cfg   = tl_pkg::TlDefaultCfg,
  parameter  tl_pkg::tl_level_e Level = tl_pkg::UH,
  // Violations raise `$error`, which stops the simulation on the first one — the right default for
  // a checker bound onto a DUT. Set `Fatal = 0` to only log and count them in `n_violations`: that
  // is how this checker's own self-test drives deliberate violations and keeps running.
  parameter  bit                Fatal = 1'b1,
  // Optional styling for the non-fatal log line: `LogStyle` is emitted before the message and
  // `LogReset` after it. Empty by default, so this checker prints plain text wherever it is reused;
  // this repo's testbenches pass the macros from tb/include/log.svh to dim expected self-test noise.
  parameter  string             LogStyle = "",
  parameter  string             LogReset = "",
  localparam type               req_t = `TL_REQ_T(cfg),
  localparam type               rsp_t = `TL_RSP_T(cfg)
) (
  input logic clk_i,
  input logic rst_ni,
  input req_t tl_req_i,
  input rsp_t tl_rsp_i
);
  import tl_pkg::*;

  localparam int unsigned ByteW  = cfg.DataWidth;   // data bus width, in bytes
  localparam int unsigned NumSrc = 2**cfg.MstWidth; // number of source IDs

  // Handshake wires (a_ready lives in rsp, d_ready lives in req).
  wire a_valid = tl_req_i.a_valid;
  wire a_ready = tl_rsp_i.a_ready;
  wire d_valid = tl_rsp_i.d_valid;
  wire d_ready = tl_req_i.d_ready;
  wire a_hs    = a_valid && a_ready;
  wire d_hs    = d_valid && d_ready;


  // Contiguous active byte-lane mask for a naturally aligned access (§4.5). For an access at least
  // as wide as the bus this yields all-ones (off == 0, n >= ByteW).
  function automatic logic [ByteW-1:0] active_mask(input logic [cfg.SizeWidth-1:0] size,
                                                   input logic [cfg.AddrWidth-1:0] addr);
    logic [ByteW-1:0] m;
    int unsigned      n, off;
    n   = 1 << size;
    off = addr % ByteW;
    m   = '0;
    for (int unsigned b = 0; b < ByteW; b++)
      if (b >= off && b < off + n) m[b] = 1'b1;
    return m;
  endfunction

  // Every failing property reports through here, so `Fatal` governs all of them uniformly and a
  // self-test can count violations instead of dying on the first one.
  int unsigned n_violations = 0;

  function automatic void violation(input string msg);
    n_violations++;
    if (Fatal) $error("[tl_assert] %s", msg);
    // The style strings are passed as arguments — a concatenated format is not a string literal, so
    // $display would print it as a bit vector instead of using it as a format.
    else       $display("%s[tl_assert] %s%s", LogStyle, msg, LogReset);
  endfunction

  `define TLA(__lbl, __prop, __msg) \
    __lbl: assert property (@(posedge clk_i) disable iff (!rst_ni) (__prop)) \
      else violation(__msg);

  // A-channel legality: each beat must be well-formed whenever presented (`a_valid`), accepted or not.
  `TLA(a_opcode_legal_c, a_valid |-> a_opcode_legal(tl_req_i.a.opcode, Level),
       "illegal A opcode for the configured conformance level")
  `TLA(a_tlul_single_word, a_valid |-> ((Level != UL) || (int'(tl_req_i.a.size) <= $clog2(ByteW))),
       "TL-UL access size exceeds a single bus word")
  `TLA(a_addr_aligned, a_valid |-> ((tl_req_i.a.address & ((1 << tl_req_i.a.size) - 1)) == 0),
       "A address is not aligned to a_size")
  `TLA(a_mask_full, (a_valid && (tl_req_i.a.opcode != PutPartialData)) |->
         (tl_req_i.a.mask == active_mask(tl_req_i.a.size, tl_req_i.a.address)),
       "A mask is not the natural contiguous mask for size/address")
  `TLA(a_mask_partial, (a_valid && (tl_req_i.a.opcode == PutPartialData)) |->
         ((tl_req_i.a.mask & ~active_mask(tl_req_i.a.size, tl_req_i.a.address)) == '0),
       "PutPartialData mask selects inactive byte lanes")
  `TLA(a_corrupt_data_only, (a_valid && !a_opcode_has_data(tl_req_i.a.opcode)) |-> !tl_req_i.a.corrupt,
       "A corrupt asserted on a non-data opcode")

  // D-channel legality.
  `TLA(d_corrupt_data_only, (d_valid && !d_opcode_has_data(tl_rsp_i.d.opcode)) |-> !tl_rsp_i.d.corrupt,
       "D corrupt asserted on a non-data opcode")
  `TLA(d_denied_implies_corrupt,
       (d_valid && d_opcode_has_data(tl_rsp_i.d.opcode) && tl_rsp_i.d.denied) |-> tl_rsp_i.d.corrupt,
       "a denied data response must mark its beats corrupt")

  `undef TLA

  // Reset: valids must be low during reset.
  a_reset_valid_low: assert property (@(posedge clk_i) !rst_ni |-> !a_valid)
    else violation("a_valid high during reset");
  d_reset_valid_low: assert property (@(posedge clk_i) !rst_ni |-> !d_valid)
    else violation("d_valid high during reset");

  localparam type chan_a_t = `TL_CHAN_A_T(cfg);
  localparam type chan_d_t = `TL_CHAN_D_T(cfg);

  // A burst is "in progress" from the first beat's acceptance until the last. That state is exactly
  // "beats still outstanding", i.e. `*_left_q != 0`, so no separate in-progress flag is kept.
  int unsigned a_left_q;    // A beats remaining after the current one (0 = no A burst in progress)
  chan_a_t     a_fbeat_q;   // captured first beat of the A burst

  int unsigned d_left_q;    // D beats remaining after the current one (0 = no D burst in progress)
  chan_d_t     d_fbeat_q;   // captured first beat of the D burst

  // Every burst beat must repeat the captured first beat's control fields; data/mask/corrupt vary.
  a_burst_const: assert property (@(posedge clk_i) disable iff (!rst_ni)
    ((a_left_q != 0) && a_valid) |-> (tl_req_i.a.opcode  == a_fbeat_q.opcode &&
                                 tl_req_i.a.param   == a_fbeat_q.param  &&
                                 tl_req_i.a.size    == a_fbeat_q.size   &&
                                 tl_req_i.a.source  == a_fbeat_q.source &&
                                 tl_req_i.a.address == a_fbeat_q.address))
    else violation("A burst control signals changed before the burst completed");

  d_burst_const: assert property (@(posedge clk_i) disable iff (!rst_ni)
    ((d_left_q != 0) && d_valid) |-> (tl_rsp_i.d.opcode == d_fbeat_q.opcode &&
                                 tl_rsp_i.d.param  == d_fbeat_q.param  &&
                                 tl_rsp_i.d.size   == d_fbeat_q.size   &&
                                 tl_rsp_i.d.source == d_fbeat_q.source &&
                                 tl_rsp_i.d.sink   == d_fbeat_q.sink   &&
                                 tl_rsp_i.d.denied == d_fbeat_q.denied))
    else violation("D burst control signals changed before the burst completed");

  // Outstanding-request tracking, keyed by source. A source stays outstanding from the cycle its
  // request is accepted through the cycle its response completes (§6.4), so it may not be reused for a
  // new request in between. A response may arrive as early as the same cycle as its request (§4.2),
  // so the D-side checks below also accept a request accepted this cycle.
  typedef struct packed {
    logic                     valid;
    a_opcode_e                opcode;
    logic [cfg.SizeWidth-1:0] size;
  } track_t;
  track_t track_q [NumSrc];

  // §4.2: a response's first beat may not be valid before its request's. Legal only once the source is
  // outstanding (its request was accepted earlier) or its request is presented this same cycle. This
  // is valid-level, so it fires even with `d_ready` low, unlike the handshake-level checks in the FSM.
  d_resp_not_before_req: assert property (@(posedge clk_i) disable iff (!rst_ni)
    (d_valid && (d_left_q == 0)) |-> track_q[tl_rsp_i.d.source].valid ||
      (a_valid && (a_left_q == 0) && (tl_req_i.a.source == tl_rsp_i.d.source)))
    else violation($sformatf("§4.2: D response for source %0d presented before its request",
                             tl_rsp_i.d.source));

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      for (int unsigned i = 0; i < NumSrc; i++) track_q[i] <= '0;
      a_left_q <= 0;
      d_left_q <= 0;
    end else begin
      automatic logic [cfg.MstWidth-1:0] a_src = tl_req_i.a.source;
      automatic logic [cfg.MstWidth-1:0] d_src = tl_rsp_i.d.source;
      automatic int unsigned a_nb =
          tl_num_beats(a_opcode_has_data(tl_req_i.a.opcode), int'(tl_req_i.a.size), ByteW);
      automatic int unsigned d_nb =
          tl_num_beats(d_opcode_has_data(tl_rsp_i.d.opcode), int'(tl_rsp_i.d.size), ByteW);
      automatic bit a_new  = a_hs && (a_left_q == 0);                               // first request beat
      automatic bit d_new  = d_hs && (d_left_q == 0);                               // first response beat
      automatic bit d_done = d_hs && ((d_new && d_nb == 1) || (d_left_q == 1));
      automatic logic [cfg.MstWidth-1:0] d_done_src = (d_left_q != 0) ? d_fbeat_q.source : d_src;

      // A channel: advance the burst FSM; on a first beat, check source uniqueness.
      if (a_hs) begin
        if (a_new) begin
          src_unique: assert (!track_q[a_src].valid)
            else violation($sformatf("A source %0d reused while a response is still outstanding",
                                     a_src));
          if (a_nb > 1) begin
            a_left_q  <= a_nb - 1;
            a_fbeat_q <= tl_req_i.a;
          end
        end else begin
          a_left_q <= a_left_q - 1;  // reaching 0 ends the burst
        end
      end

      // D channel: advance the burst FSM; on a first beat, check response correspondence.
      if (d_hs) begin
        if (d_new) begin
          // The response must match a request: one accepted earlier (`outst`) or one accepted this
          // same cycle (`conc`). `conc` needs `a_ready`, which enforces §4.2's same-cycle ready rule.
          automatic bit                       outst  = track_q[d_src].valid;
          automatic bit                       conc   = a_new && (a_src == d_src);
          automatic a_opcode_e                exp_op = outst ? track_q[d_src].opcode : tl_req_i.a.opcode;
          automatic logic [cfg.SizeWidth-1:0] exp_sz = outst ? track_q[d_src].size   : tl_req_i.a.size;
          resp_has_req: assert (outst || conc)
            else violation($sformatf("D response for source %0d with no matching (accepted) request",
                                     d_src));
          if (outst || conc) begin
            d_opcode_corresponds: assert (tl_rsp_i.d.opcode == a_to_d_opcode(exp_op))
              else violation($sformatf("D opcode does not correspond to the request for source %0d",
                                       d_src));
            d_size_corresponds: assert (tl_rsp_i.d.size == exp_sz)
              else violation($sformatf("D size does not echo the request size for source %0d",
                                       d_src));
          end
          if (d_nb > 1) begin
            d_left_q  <= d_nb - 1;
            d_fbeat_q <= tl_rsp_i.d;
          end
        end else begin
          d_left_q <= d_left_q - 1;  // reaching 0 ends the burst
        end
      end

      if (a_new) begin
        track_q[a_src].valid  <= 1'b1;
        track_q[a_src].opcode <= tl_req_i.a.opcode;
        track_q[a_src].size   <= tl_req_i.a.size;
      end
      if (d_done) begin
        track_q[d_done_src].valid <= 1'b0;
      end
    end
  end

endmodule
