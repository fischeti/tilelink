// TileLink multiplexer: `NumPorts` subordinate ports to one manager port.
//
// A: requests from all ports are arbitrated round robin. A multi-beat request keeps A until its
// last beat. The port index goes into the upper source bits, so the manager port's source is
// `$clog2(NumPorts)` bits wider: its config is `tl_pkg::tl_mux_cfg(Cfg, NumPorts)`.
// D: each response goes back to the port in its upper source bits, with those bits removed. All
// beats of a response have the same source, so a D burst stays on one port.
//
// A and D are independent; the mux adds no latency. Add `tl_cut` to cut paths.

`include "tilelink/typedef.svh"
`include "common_cells/registers.svh"

module tl_mux #(
  parameter  tl_pkg::tl_cfg_t Cfg       = tl_pkg::TlDefaultCfg,
  parameter  int unsigned     NumPorts  = 2,
  localparam tl_pkg::tl_cfg_t MstCfg    = tl_pkg::tl_mux_cfg(Cfg, NumPorts),
  localparam type             slv_req_t = `TL_REQ_T(Cfg),
  localparam type             slv_rsp_t = `TL_RSP_T(Cfg),
  localparam type             mst_req_t = `TL_REQ_T(MstCfg),
  localparam type             mst_rsp_t = `TL_RSP_T(MstCfg)
) (
  input  logic clk_i,
  input  logic rst_ni,
  /// Subordinate ports, facing the masters.
  input  slv_req_t [NumPorts-1:0] slv_reqs_i,
  output slv_rsp_t [NumPorts-1:0] slv_rsps_o,
  /// Manager port, facing the slave.
  output mst_req_t mst_req_o,
  input  mst_rsp_t mst_rsp_i
);
  import tl_pkg::*;

  if (NumPorts == 1) begin : gen_pass_through
    // No port bits: both sides have the same config.
    assign mst_req_o     = slv_reqs_i[0];
    assign slv_rsps_o[0] = mst_rsp_i;
  end else begin : gen_mux
    localparam int unsigned PortW    = $clog2(NumPorts);
    localparam type         port_t   = logic [PortW-1:0];
    localparam type         chan_a_t = `TL_CHAN_A_T(Cfg);

    // Beat counter: wide enough for the largest burst, `2**MaxSize` bytes.
    localparam int unsigned MaxSize = 2 ** Cfg.SizeWidth - 1;
    localparam int unsigned LgBytes = $clog2(Cfg.DataWidth);
    localparam int unsigned CntW    = (MaxSize > LgBytes) ? (MaxSize - LgBytes) : 1;
    typedef logic [CntW-1:0] cnt_t;

    // ----------------------------------------------------------------------------------------------
    // A: round-robin arbitration, locked during a burst
    // ----------------------------------------------------------------------------------------------

    cnt_t  a_left_d, a_left_q; // beats left in the burst
    port_t a_sel_d, a_sel_q;   // port of the burst in progress
    logic [NumPorts-1:0]    a_valid, a_req, a_gnt;
    chan_a_t [NumPorts-1:0] a_in;
    chan_a_t a_out;
    logic    a_out_valid;
    port_t   a_idx;
    logic    a_hs;

    for (genvar i = 0; i < NumPorts; i++) begin : gen_a_in
      assign a_valid[i] = slv_reqs_i[i].a_valid;
      assign a_in[i]    = slv_reqs_i[i].a;
    end

    // During a burst only its port may win. The arbiter grants only ports that request, so a
    // masked port never sees `a_ready`.
    assign a_req = (a_left_q != '0) ? (a_valid & (NumPorts'(1) << a_sel_q)) : a_valid;

    cc_rr_arb_tree #(
      .NumIn    (NumPorts),
      .data_t   (chan_a_t),
      .AxiVldRdy(1'b0),
      .LockIn   (1'b0) // a master may lower `a_valid` before the beat is accepted (§4.1)
    ) i_a_arb (
      .clk_i (clk_i),
      .rst_ni(rst_ni),
      .clr_i (1'b0),
      .rr_i  ('0),
      .req_i (a_req),
      .gnt_o (a_gnt),
      .data_i(a_in),
      .req_o (a_out_valid),
      .gnt_i (mst_rsp_i.a_ready),
      .data_o(a_out),
      .idx_o (a_idx)
    );

    assign a_hs = a_out_valid && mst_rsp_i.a_ready;

    always_comb begin
      a_left_d = a_left_q;
      a_sel_d  = a_sel_q;
      if (a_hs) begin
        if (a_left_q == '0) begin
          a_left_d = cnt_t'(tl_num_beats(a_opcode_has_data(a_out.opcode), int'(a_out.size),
                                         Cfg.DataWidth) -
                            1);
          a_sel_d  = a_idx;
        end else begin
          a_left_d = a_left_q - 1;
        end
      end
    end

    `FF(a_left_q, a_left_d, '0)
    `FF(a_sel_q, a_sel_d, '0)

    // ----------------------------------------------------------------------------------------------
    // D: route by the upper source bits
    // ----------------------------------------------------------------------------------------------

    port_t d_port;
    assign d_port = mst_rsp_i.d.source[MstCfg.MstWidth-1 -: PortW];

    // ----------------------------------------------------------------------------------------------
    // Ports
    // ----------------------------------------------------------------------------------------------

    always_comb begin
      mst_req_o.a.opcode  = a_out.opcode;
      mst_req_o.a.param   = a_out.param;
      mst_req_o.a.size    = a_out.size;
      mst_req_o.a.source  = {a_idx, a_out.source};
      mst_req_o.a.address = a_out.address;
      mst_req_o.a.mask    = a_out.mask;
      mst_req_o.a.data    = a_out.data;
      mst_req_o.a.corrupt = a_out.corrupt;
      mst_req_o.a_valid   = a_out_valid;
      mst_req_o.d_ready   = 1'b0;
      for (int unsigned i = 0; i < NumPorts; i++) begin
        if (d_port == port_t'(i)) mst_req_o.d_ready = slv_reqs_i[i].d_ready;
      end
    end

    always_comb begin
      for (int unsigned i = 0; i < NumPorts; i++) begin
        slv_rsps_o[i].a_ready   = a_gnt[i];
        slv_rsps_o[i].d.opcode  = mst_rsp_i.d.opcode;
        slv_rsps_o[i].d.param   = mst_rsp_i.d.param;
        slv_rsps_o[i].d.size    = mst_rsp_i.d.size;
        slv_rsps_o[i].d.source  = mst_rsp_i.d.source[Cfg.MstWidth-1:0];
        slv_rsps_o[i].d.sink    = mst_rsp_i.d.sink;
        slv_rsps_o[i].d.denied  = mst_rsp_i.d.denied;
        slv_rsps_o[i].d.data    = mst_rsp_i.d.data;
        slv_rsps_o[i].d.corrupt = mst_rsp_i.d.corrupt;
        slv_rsps_o[i].d_valid   = mst_rsp_i.d_valid && (d_port == port_t'(i));
      end
    end
  end

endmodule
