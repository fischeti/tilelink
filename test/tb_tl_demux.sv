// Test for `tl_demux` on TL-UH and TL-UL links, with four ports: three `tl_sim_mem` at 0x00..0xbf,
// `tl_err_slv` for the rest.
//   * Random Get/Put traffic, 4 in flight, memories answer out of order: scoreboard and all checkers
//     clean, every port used, no beat lost or duplicated.
//   * TL-UH: after the first beat of a burst the select is random: the demux must hold it.
//   * Responses from several ports compete for D: multi-beat ones must not interleave.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_demux;
  import tl_pkg::*;
  import tl_test_pkg::*;
  import tl_tb_pkg::tl_testcase;

  // TL-UL links: single beats only.
  (* astli_sweep = "UL, UH" *)
  parameter tl_level_e Level = UH;

  localparam tl_cfg_t Cfg = (Level == UL) ? tl_ul_cfg(.data_width(4), .mst_width(2)) :
                            tl_uh_cfg(.data_width(4), .size_width(3), .mst_width(2));
  `TL_TYPEDEF_ALL(tl, Cfg)

  localparam time         TCLK     = 10ns;
  localparam time         TA       = 2ns;  // drive delay
  localparam time         TT       = 8ns;  // sample delay
  localparam int unsigned NTxn     = 1000;
  localparam int unsigned NumPorts = 4;
  localparam int unsigned NumMem   = 3;    // ports 0..2; port 3 is the error slave
  localparam int unsigned MemBytes = 'h40; // bytes per memory
  localparam tl_addr_t    ErrBase  = 'hc0; // first unmapped address

  typedef logic [1:0] select_t;

  logic clk, rst_n;
  initial begin
    clk = 1'b0;
    forever #(TCLK / 2) clk = ~clk;
  end

  // ------------------------------------------------------------------------------------------------
  // Master side and address decode
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(Cfg)
  ) up (
    .clk_i(clk)
  );

  tl_req_t up_req;
  tl_rsp_t up_rsp;
  `TL_ASSIGN_TO_REQ(up_req, up)
  `TL_ASSIGN_FROM_RESP(up, up_rsp)

  // Memory `i` holds `[i * MemBytes, (i + 1) * MemBytes)`; rule `i` is memory `i`.
  typedef tl_addr_t [NumMem-1:0] addrs_t;
  function automatic addrs_t mem_addrs(input int unsigned offset);
    for (int unsigned i = 0; i < NumMem; i++) mem_addrs[i] = tl_addr_t'(i * MemBytes + offset);
  endfunction

  logic [chl_pkg::idx_width(NumMem)-1:0] dec_idx;
  logic    dec_hit;
  select_t dec_sel;
  chl_addr_decode #(
    .AddrWidth(Cfg.AddrWidth),
    .NumRules (NumMem),
    .FirstAddr(mem_addrs(0)),
    .LastAddr (mem_addrs(MemBytes - 1))
  ) i_dec (
    .addr_i (up_req.a.address),
    .hit_o  (dec_hit),
    .match_o(),
    .idx_o  (dec_idx)
  );
  assign dec_sel = dec_hit ? select_t'(dec_idx) : select_t'(NumMem);

  // After the first beat of a burst, drive a random select. `tl_demux` must ignore it.
  int unsigned a_left; // A beats left in the upstream burst
  select_t     a_sel_q, junk_sel, sel;
  initial forever @(posedge clk) begin
    junk_sel <= select_t'($urandom);
    if (rst_n && up_req.a_valid && up_rsp.a_ready) begin
      if (a_left == 0) begin
        a_left  <= tl_num_beats(a_opcode_has_data(up_req.a.opcode), int'(up_req.a.size),
                                Cfg.DataWidth) -
                   1;
        a_sel_q <= dec_sel;
      end else begin
        a_left <= a_left - 1;
      end
    end
  end
  assign sel = (a_left != 0) ? junk_sel : dec_sel;

  // ------------------------------------------------------------------------------------------------
  // DUT and slaves
  // ------------------------------------------------------------------------------------------------

  tl_req_t [NumPorts-1:0] dn_req;
  tl_rsp_t [NumPorts-1:0] dn_rsp;

  tl_demux #(
    .Cfg     (Cfg),
    .NumPorts(NumPorts)
  ) i_dut (
    .clk_i         (clk),
    .rst_ni        (rst_n),
    .slv_req_i     (up_req),
    .slv_a_select_i(sel),
    .slv_rsp_o     (up_rsp),
    .mst_reqs_o    (dn_req),
    .mst_rsps_i    (dn_rsp)
  );

  for (genvar i = 0; i < NumMem; i++) begin : gen_mem
    tl_sim_mem #(
      .Cfg           (Cfg),
      .MaxOutstanding(4),
      .OutOfOrder    (1'b1),
      .MaxStall      (4)
    ) i_mem (
      .clk_i   (clk),
      .rst_ni  (rst_n),
      .inject_i(1'b0),
      .req_i   (dn_req[i]),
      .rsp_o   (dn_rsp[i])
    );
  end

  tl_err_slv #(
    .Cfg(Cfg)
  ) i_err (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(dn_req[NumMem]),
    .slv_rsp_o(dn_rsp[NumMem])
  );

  // ------------------------------------------------------------------------------------------------
  // Checkers and counters
  // ------------------------------------------------------------------------------------------------

  // Fatal(0) so the test can count violations.
  tl_assert #(
    .Cfg  (Cfg),
    .Fatal(1'b0)
  ) i_chk_up (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(up_req),
    .tl_rsp_i(up_rsp)
  );

  int unsigned dn_viol[NumPorts];   // protocol violations per port
  int unsigned dn_msgs[NumPorts];   // A messages per port
  int unsigned dn_a_beats[NumPorts];
  int unsigned dn_d_beats[NumPorts];
  int unsigned dn_denied[NumPorts]; // denied D beats per port
  for (genvar i = 0; i < NumPorts; i++) begin : gen_port
    tl_assert #(
      .Cfg  (Cfg),
      .Fatal(1'b0)
    ) i_chk (
      .clk_i   (clk),
      .rst_ni  (rst_n),
      .tl_req_i(dn_req[i]),
      .tl_rsp_i(dn_rsp[i])
    );
    assign dn_viol[i] = i_chk.n_violations;

    int unsigned left; // A beats left in this port's burst
    initial forever @(posedge clk) begin
      if (rst_n && dn_req[i].a_valid && dn_rsp[i].a_ready) begin
        dn_a_beats[i] <= dn_a_beats[i] + 1;
        if (left == 0) begin
          dn_msgs[i] <= dn_msgs[i] + 1;
          left       <= tl_num_beats(a_opcode_has_data(dn_req[i].a.opcode), int'(dn_req[i].a.size),
                                     Cfg.DataWidth) -
                        1;
        end else begin
          left <= left - 1;
        end
      end
      if (rst_n && dn_rsp[i].d_valid && dn_req[i].d_ready) begin
        dn_d_beats[i] <= dn_d_beats[i] + 1;
        if (dn_rsp[i].d.denied) dn_denied[i] <= dn_denied[i] + 1;
      end
    end
  end

  // Upstream beats, junk selects during bursts, and cycles with D contention.
  int unsigned up_a_beats, up_d_beats, n_junk, n_d_contend;
  initial forever @(posedge clk) begin
    if (rst_n) begin
      if (up_req.a_valid && up_rsp.a_ready) up_a_beats <= up_a_beats + 1;
      if (up_rsp.d_valid && up_req.d_ready) up_d_beats <= up_d_beats + 1;
      if (up_req.a_valid && (a_left != 0) && (junk_sel != a_sel_q)) n_junk <= n_junk + 1;
      if ($countones({dn_rsp[0].d_valid, dn_rsp[1].d_valid, dn_rsp[2].d_valid, dn_rsp[3].d_valid}) >
          1) begin
        n_d_contend <= n_d_contend + 1;
      end
    end
  end

  function automatic int unsigned sum(input int unsigned v[NumPorts]);
    int unsigned s = 0;
    foreach (v[i]) s += v[i];
    return s;
  endfunction

  // ------------------------------------------------------------------------------------------------
  // Agents
  // ------------------------------------------------------------------------------------------------

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;

  /// Requests to unmapped addresses must be denied.
  class demux_scoreboard extends tl_scoreboard #(.Cfg(Cfg));
    function new(mailbox #(a_beat_t) a_mbx, mailbox #(d_beat_t) d_mbx);
      super.new(a_mbx, d_mbx);
    endfunction
    virtual function bit expect_denied(input a_beat_t a0);
      return a0.address >= ErrBase;
    endfunction
  endclass

  // A 256-byte range covers all ports. No two requests in flight overlap.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                           .AddrSpaceBytes(256), .MaxOutstanding(4), .NoAddrOverlap(1'b1), .MaxDStall(2)) master_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;

  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;
  master_t            mst;
  monitor_t           mon;
  demux_scoreboard    sb;
  tl_testcase         tc;

  initial begin
    tc    = new($sformatf("tb_tl_demux[Level=%s]", Level.name()));
    a_mbx = new();
    d_mbx = new();
    mst   = new(up);
    mon   = new(up, a_mbx, d_mbx);
    sb    = new(a_mbx, d_mbx);
    mst.reset();
    rst_n = 1'b0;
    repeat (4) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    mon.monitor();
    fork
      sb.run();
    join_none
    ;

    mst.run(NTxn); // returns after the last response
    repeat (20) @(posedge clk);

    tc.check((sb.n_errors == 0) && (sb.n_msgs == NTxn) && (sb.n_pending() == 0),
             $sformatf("%0d random memory ops, 4 in flight -> scoreboard clean", NTxn),
             $sformatf("checked %0d messages, %0d reordered, %0d errors", sb.n_msgs, sb.n_reordered,
                       sb.n_errors));
    tc.check((i_chk_up.n_violations == 0) && (sum(dn_viol) == 0), "checkers silent on all ports",
             $sformatf("%0d up, %0d/%0d/%0d/%0d down", i_chk_up.n_violations, dn_viol[0],
                       dn_viol[1], dn_viol[2], dn_viol[3]));
    tc.check((dn_msgs[0] > 0) &&
             (dn_msgs[1] > 0) &&
             (dn_msgs[2] > 0) &&
             (dn_msgs[3] > 0) &&
             (sum(dn_msgs) == NTxn),
             "every port gets requests, each request goes to one port",
             $sformatf("%0d/%0d/%0d/%0d messages", dn_msgs[0], dn_msgs[1], dn_msgs[2], dn_msgs[3]));
    tc.check((dn_denied[NumMem] > 0) && (sum(dn_denied) == dn_denied[NumMem]),
             "only the error slave denies", $sformatf("%0d denied beats", dn_denied[NumMem]));
    tc.check((sum(dn_a_beats) == up_a_beats) && (sum(dn_d_beats) == up_d_beats),
             "beat counts match -> nothing lost or duplicated",
             $sformatf("A %0d/%0d, D %0d/%0d up/down", up_a_beats, sum(dn_a_beats), up_d_beats,
                       sum(dn_d_beats)));
    if (Level == UH) tc.check(n_junk > 0, "select changes during bursts -> demux holds it",
                              $sformatf("%0d beats with a different select", n_junk));
    tc.check(n_d_contend > 0, "several ports respond at once -> D arbitrated",
             $sformatf("%0d cycles", n_d_contend));

    tc.finish();
  end

  // Timeout counts as a failure.
  initial begin
    #10ms;
    tc.abort("timeout");
  end
endmodule
