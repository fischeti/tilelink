// TileLink demultiplexer: one subordinate port to `NumPorts` manager ports.
//
// A: each message goes to the port given by `slv_a_select_i`. The select is taken on the first beat
// and held for the rest of a burst, so later beats may carry any select.
// D: responses from all ports are arbitrated round robin. A multi-beat response keeps the D channel
// until its last beat, since beats of different messages may not interleave (spec §4.2).
//
// Each source has at most one request in flight, so responses need no ordering and the demux keeps
// no per-source state. A and D are independent; the demux adds no latency. Add `tl_cut` to cut paths.

`include "tilelink/typedef.svh"
`include "common_cells/registers.svh"
`include "common_cells/assertions.svh"

module tl_demux #(
  parameter  tl_pkg::tl_cfg_t Cfg      = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     NumPorts = 2,
  localparam type             req_t    = `TL_REQ_T(Cfg),
  localparam type             rsp_t    = `TL_RSP_T(Cfg),
  localparam type             select_t = logic [cc_pkg::idx_width(NumPorts)-1:0]
) (
  input  logic    clk_i,
  input  logic    rst_ni,
  /// Subordinate port, facing the master.
  input  req_t    slv_req_i,
  /// Manager port for the A beat on `slv_req_i`. Must be below `NumPorts` while `a_valid` is high.
  input  select_t slv_a_select_i,
  output rsp_t    slv_rsp_o,
  /// Manager ports, facing the slaves.
  output req_t [NumPorts-1:0] mst_reqs_o,
  input  rsp_t [NumPorts-1:0] mst_rsps_i
);
  import tl_pkg::*;
  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)
  localparam type chan_d_t = `TL_CHAN_D_T(Cfg);

  // Beat counter: wide enough for the largest burst, `2**MaxSize` bytes.
  localparam int unsigned MaxSize = 2 ** Cfg.SizeWidth - 1;
  localparam int unsigned LgBytes = $clog2(Cfg.DataWidth);
  localparam int unsigned CntW    = (MaxSize > LgBytes) ? (MaxSize - LgBytes) : 1;
  typedef logic [CntW-1:0] cnt_t;

  // ------------------------------------------------------------------------------------------------
  // A: route by select, held during a burst
  // ------------------------------------------------------------------------------------------------

  cnt_t    a_left_d, a_left_q; // beats left in the burst; nonzero while a burst is in progress
  select_t a_sel_d, a_sel_q;   // port of the burst in progress
  select_t a_sel;
  logic    a_hs;

  assign a_sel = (a_left_q != '0) ? a_sel_q : slv_a_select_i;
  assign a_hs  = slv_req_i.a_valid && slv_rsp_o.a_ready;

  always_comb begin
    a_left_d = a_left_q;
    a_sel_d  = a_sel_q;
    if (a_hs) begin
      if (a_left_q == '0) begin
        a_left_d = cnt_t'(tl_num_beats(a_opcode_has_data(slv_req_i.a.opcode),
                                       int'(slv_req_i.a.size), Cfg.DataWidth) -
                          1);
        a_sel_d  = slv_a_select_i;
      end else begin
        a_left_d = a_left_q - 1;
      end
    end
  end

  `FF(a_left_q, a_left_d, '0)
  `FF(a_sel_q, a_sel_d, '0)

  `ASSERT(a_select_in_range, slv_req_i.a_valid |-> (a_sel < NumPorts), clk_i, !rst_ni,
          "slv_a_select_i is not below NumPorts")

  // ------------------------------------------------------------------------------------------------
  // D: round-robin arbitration, locked during a burst
  // ------------------------------------------------------------------------------------------------

  cnt_t    d_left_d, d_left_q; // beats left in the burst
  select_t d_sel_d, d_sel_q;   // port of the burst in progress
  logic [NumPorts-1:0]    d_valid, d_req, d_gnt;
  chan_d_t [NumPorts-1:0] d_in;
  chan_d_t d_out;
  logic    d_out_valid;
  select_t d_idx;
  logic    d_hs;

  for (genvar i = 0; i < NumPorts; i++) begin : gen_d_in
    assign d_valid[i] = mst_rsps_i[i].d_valid;
    assign d_in[i]    = mst_rsps_i[i].d;
  end

  // During a burst only its port may win. The arbiter grants only ports that request, so a masked
  // port never sees `d_ready`.
  assign d_req = (d_left_q != '0) ? (d_valid & (NumPorts'(1) << d_sel_q)) : d_valid;

  cc_rr_arb_tree #(
    .NumIn    (NumPorts),
    .data_t   (chan_d_t),
    .AxiVldRdy(1'b0),
    .LockIn   (1'b0) // a slave may lower `d_valid` before the beat is accepted (§4.1)
  ) i_d_arb (
    .clk_i (clk_i),
    .rst_ni(rst_ni),
    .clr_i (1'b0),
    .rr_i  ('0),
    .req_i (d_req),
    .gnt_o (d_gnt),
    .data_i(d_in),
    .req_o (d_out_valid),
    .gnt_i (slv_req_i.d_ready),
    .data_o(d_out),
    .idx_o (d_idx)
  );

  assign d_hs = d_out_valid && slv_req_i.d_ready;

  always_comb begin
    d_left_d = d_left_q;
    d_sel_d  = d_sel_q;
    if (d_hs) begin
      if (d_left_q == '0) begin
        d_left_d = cnt_t'(tl_num_beats(d_opcode_has_data(d_out.opcode), int'(d_out.size),
                                       Cfg.DataWidth) -
                          1);
        d_sel_d  = d_idx;
      end else begin
        d_left_d = d_left_q - 1;
      end
    end
  end

  `FF(d_left_q, d_left_d, '0)
  `FF(d_sel_q, d_sel_d, '0)

  // ------------------------------------------------------------------------------------------------
  // Ports
  // ------------------------------------------------------------------------------------------------

  always_comb begin
    for (int unsigned i = 0; i < NumPorts; i++) begin
      mst_reqs_o[i].a       = slv_req_i.a;
      mst_reqs_o[i].a_valid = slv_req_i.a_valid && (a_sel == select_t'(i));
      mst_reqs_o[i].d_ready = d_gnt[i];
    end
  end

  always_comb begin
    slv_rsp_o.a_ready = 1'b0;
    for (int unsigned i = 0; i < NumPorts; i++) begin
      if (a_sel == select_t'(i)) slv_rsp_o.a_ready = mst_rsps_i[i].a_ready;
    end
    slv_rsp_o.d       = d_out;
    slv_rsp_o.d_valid = d_out_valid;
  end

endmodule
