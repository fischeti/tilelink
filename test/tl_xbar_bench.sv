// Checks for one `tl_xbar` configuration. `tb_tl_xbar` calls `run()` once per instance.
//
// Three masters, three `tl_sim_mem` slaves. Master `m` owns the window `[m * 0x400, (m+1) * 0x400)`:
// `0x000..0x2ff` of it map to memories 0..2, `0x300..0x3ff` are unmapped. Masters 0 and 1 have no
// default port, so their unmapped requests are denied; master 2 sends them to memory 0.
//   * Random Get/Put traffic from all masters, 4 in flight each: scoreboards and checkers clean,
//     every master reaches every memory, unmapped requests denied or sent to the default port.
//   * One Get on a quiet bus: each channel takes exactly `NumCuts` cycles from port to port.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"
`include "log.svh"

module tl_xbar_bench #(
  parameter int unsigned NumCuts = 0,
  parameter time         TA      = 2ns, // drive delay
  parameter time         TT      = 8ns  // sample delay
) (
  input logic clk_i,
  input logic rst_ni
);
  import tl_pkg::*;
  import tl_test_pkg::*;
  import tl_tb_pkg::tl_testcase;

  localparam int unsigned NumSlv     = 3;
  localparam int unsigned NumMst     = 3;
  localparam int unsigned NumRules   = NumSlv * NumMst;
  localparam int unsigned NTxn       = 400;   // requests per master
  localparam int unsigned Win        = 'h400; // bytes per master
  localparam int unsigned MemBytes   = 'h100; // bytes per memory in each window
  localparam int unsigned DefaultSlv = 2;     // the master with a default port

  localparam tl_cfg_t Cfg = '{DataWidth: 4, AddrWidth: 32, SizeWidth: 3, MstWidth: 2, SlvWidth: 1};
  localparam tl_cfg_t MstCfg = tl_mux_cfg(Cfg, NumSlv);
  `TL_TYPEDEF_ALL(tl, Cfg)
  `TL_TYPEDEF_ALL(mst, MstCfg)

  typedef logic [1:0] mst_idx_t;

  // Rule `m * NumMst + j`: memory `j` in the window of master `m`.
  typedef tl_addr_t [NumRules-1:0] addrs_t;
  typedef mst_idx_t [NumRules-1:0] ports_t;
  function automatic addrs_t rule_addrs(input int unsigned offset);
    for (int unsigned m = 0; m < NumSlv; m++) begin
      for (int unsigned j = 0; j < NumMst; j++) begin
        rule_addrs[m*NumMst+j] = tl_addr_t'(m * Win + j * MemBytes + offset);
      end
    end
  endfunction
  function automatic ports_t rule_ports();
    for (int unsigned r = 0; r < NumRules; r++) rule_ports[r] = mst_idx_t'(r % NumMst);
  endfunction

  int unsigned cyc;
  always_ff @(posedge clk_i) cyc <= cyc + 1;

  // ------------------------------------------------------------------------------------------------
  // DUT and slaves
  // ------------------------------------------------------------------------------------------------

  tl_req_t [NumSlv-1:0]  up_req;
  tl_rsp_t [NumSlv-1:0]  up_rsp;
  mst_req_t [NumMst-1:0] dn_req;
  mst_rsp_t [NumMst-1:0] dn_rsp;
  logic [NumSlv-1:0]     en_default;
  mst_idx_t [NumSlv-1:0] default_port;

  for (genvar m = 0; m < NumSlv; m++) begin : gen_default
    assign en_default[m]   = (m == DefaultSlv);
    assign default_port[m] = '0;
  end

  tl_xbar #(
    .Cfg          (Cfg),
    .NumSlvPorts  (NumSlv),
    .NumMstPorts  (NumMst),
    .NumRules     (NumRules),
    .NumCuts      (NumCuts),
    .RuleFirstAddr(rule_addrs(0)),
    .RuleLastAddr (rule_addrs(MemBytes - 1)),
    .RuleMstPort  (rule_ports())
  ) i_dut (
    .clk_i                (clk_i),
    .rst_ni               (rst_ni),
    .slv_reqs_i           (up_req),
    .slv_rsps_o           (up_rsp),
    .mst_reqs_o           (dn_req),
    .mst_rsps_i           (dn_rsp),
    .en_default_mst_port_i(en_default),
    .default_mst_port_i   (default_port)
  );

  int unsigned dn_viol[NumMst];
  int unsigned hits[NumMst][NumSlv]; // A messages per memory and master

  for (genvar j = 0; j < NumMst; j++) begin : gen_mem
    tl_sim_mem #(
      .Cfg           (MstCfg),
      .MaxOutstanding(4 * NumSlv),
      .OutOfOrder    (1'b1),
      .MaxStall      (4)
    ) i_mem (
      .clk_i   (clk_i),
      .rst_ni  (rst_ni),
      .inject_i(1'b0),
      .req_i   (dn_req[j]),
      .rsp_o   (dn_rsp[j])
    );

    tl_assert #(
      .Cfg     (MstCfg),
      .Level   (UH),
      .Fatal   (1'b0),
      .LogStyle(`TL_DIM),
      .LogReset(`TL_RST)
    ) i_chk (
      .clk_i   (clk_i),
      .rst_ni  (rst_ni),
      .tl_req_i(dn_req[j]),
      .tl_rsp_i(dn_rsp[j])
    );
    assign dn_viol[j] = i_chk.n_violations;

    // The upper source bits name the master.
    int unsigned left;
    always_ff @(posedge clk_i) begin
      if (rst_ni && dn_req[j].a_valid && dn_rsp[j].a_ready) begin
        if (left == 0) begin
          automatic int unsigned m = int'(dn_req[j].a.source[MstCfg.MstWidth-1 -: 2]);
          hits[j][m] <= hits[j][m] + 1;
          left       <= tl_num_beats(a_opcode_has_data(dn_req[j].a.opcode), int'(dn_req[j].a.size),
                                     Cfg.DataWidth) -
                        1;
        end else begin
          left <= left - 1;
        end
      end
    end
  end

  // ------------------------------------------------------------------------------------------------
  // One master, monitor and scoreboard per subordinate port
  // ------------------------------------------------------------------------------------------------

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;

  /// Unmapped requests must be denied, unless the port has a default.
  class xbar_scoreboard extends tl_scoreboard #(.Cfg(Cfg));
    bit deny_unmapped;
    function new(mailbox #(a_beat_t) a_mbx, mailbox #(d_beat_t) d_mbx, input bit deny_unmapped);
      super.new(a_mbx, d_mbx);
      this.deny_unmapped = deny_unmapped;
    endfunction
    virtual function bit expect_denied(input a_beat_t a0);
      return deny_unmapped && ((a0.address % Win) >= NumMst * MemBytes);
    endfunction
  endclass

  // Results per master, written when its traffic is done.
  bit          done[NumSlv];
  int unsigned up_viol[NumSlv];
  int unsigned up_denied[NumSlv]; // denied D beats
  int unsigned sb_msgs[NumSlv];
  int unsigned sb_errors[NumSlv];
  int unsigned sb_pending[NumSlv];
  int unsigned sb_reord[NumSlv];

  // Latency probe on master 0 and memory 0: cycle of the first valid on each side.
  bit          probe, lat_done;
  bit          up_a_seen, dn_a_seen, dn_d_seen, up_d_seen;
  int unsigned up_a_cyc, dn_a_cyc, dn_d_cyc, up_d_cyc;
  always_ff @(posedge clk_i) begin
    if (!probe) begin
      up_a_seen <= 1'b0;
      dn_a_seen <= 1'b0;
      dn_d_seen <= 1'b0;
      up_d_seen <= 1'b0;
    end else begin
      if (up_req[0].a_valid && !up_a_seen) begin
        up_a_seen <= 1'b1;
        up_a_cyc  <= cyc;
      end
      if (dn_req[0].a_valid && !dn_a_seen) begin
        dn_a_seen <= 1'b1;
        dn_a_cyc  <= cyc;
      end
      if (dn_rsp[0].d_valid && !dn_d_seen) begin
        dn_d_seen <= 1'b1;
        dn_d_cyc  <= cyc;
      end
      if (up_rsp[0].d_valid && !up_d_seen) begin
        up_d_seen <= 1'b1;
        up_d_cyc  <= cyc;
      end
    end
  end

  for (genvar i = 0; i < NumSlv; i++) begin : gen_port
    tl_if #(
      .Cfg(Cfg)
    ) bus (
      .clk_i(clk_i)
    );

    tl_req_t req;
    tl_rsp_t rsp;
    `TL_ASSIGN_TO_REQ(req, bus)
    `TL_ASSIGN_FROM_RESP(bus, rsp)
    assign up_req[i] = req;
    assign rsp       = up_rsp[i];

    tl_assert #(
      .Cfg     (Cfg),
      .Level   (UH),
      .Fatal   (1'b0),
      .LogStyle(`TL_DIM),
      .LogReset(`TL_RST)
    ) i_chk (
      .clk_i   (clk_i),
      .rst_ni  (rst_ni),
      .tl_req_i(req),
      .tl_rsp_i(rsp)
    );
    assign up_viol[i] = i_chk.n_violations;

    always_ff @(posedge clk_i) begin
      if (rst_ni && rsp.d_valid && req.d_ready && rsp.d.denied) up_denied[i] <= up_denied[i] + 1;
    end

    // No two requests in flight overlap, so the scoreboard can predict every read.
    typedef tl_rand_master #(.Cfg(Cfg), .Level(UH), .TA(TA), .TT(TT), .MemOpsOnly(1'b1),
                             .AddrSpaceBytes(Win), .AddrBase(i * Win), .MaxOutstanding(4),
                             .NoAddrOverlap(1'b1), .MaxDStall(2)) master_t;

    mailbox #(a_beat_t) a_mbx;
    mailbox #(d_beat_t) d_mbx;
    master_t            mst;
    monitor_t           mon;
    xbar_scoreboard     sb;

    initial begin
      a_mbx = new();
      d_mbx = new();
      mst   = new(bus);
      mon   = new(bus, a_mbx, d_mbx);
      sb    = new(a_mbx, d_mbx, (i != DefaultSlv));
      mst.reset(); // idle before reset ends, so no `valid` is X
      @(posedge rst_ni);
      @(posedge clk_i);

      mon.monitor();
      fork
        sb.run();
      join_none
      ;
      void'($urandom(i + 1 + 10 * NumCuts));
      mst.run(NTxn); // returns after the last response
      repeat (20) @(posedge clk_i);

      sb_msgs[i]    = sb.n_msgs;
      sb_errors[i]  = sb.n_errors;
      sb_pending[i] = sb.n_pending();
      sb_reord[i]   = sb.n_reordered;
      done[i]       = 1'b1;

      // Master 0: one Get to memory 0 once all masters are done.
      if (i == 0) begin
        automatic a_beat_t rd = new;
        foreach (done[k]) wait (done[k]);
        rd.opcode  = Get;
        rd.size    = 3'd2; // one 4-byte beat
        rd.source  = '0;   // nothing else in flight
        rd.address = 32'h0000_0040;
        rd.mask    = '1;
        probe      = 1'b1;
        mst.send_directed(rd); // returns after the response
        repeat (2) @(posedge clk_i);
        probe    = 1'b0;
        lat_done = 1'b1;
      end
    end
  end

  function automatic int unsigned sum(input int unsigned v[NumSlv]);
    int unsigned s = 0;
    foreach (v[i]) s += v[i];
    return s;
  endfunction

  /// Wait for all traffic, then record the checks.
  task automatic run(input tl_testcase tc);
    string tag = $sformatf("[NumCuts=%0d] ", NumCuts);
    bit    all_hit = 1'b1;
    wait (lat_done);

    tc.check((sum(sb_errors) == 0) && (sum(sb_msgs) == NumSlv * NTxn) && (sum(sb_pending) == 0),
             $sformatf("%s%0d masters x %0d random memory ops -> scoreboards clean", tag, NumSlv,
                       NTxn),
             $sformatf("%0d errors, %0d reordered", sum(sb_errors), sum(sb_reord)));
    tc.check((sum(up_viol) == 0) && (dn_viol[0] == 0) && (dn_viol[1] == 0) && (dn_viol[2] == 0),
             {tag, "checkers silent on all ports"},
             $sformatf("%0d/%0d/%0d up, %0d/%0d/%0d down", up_viol[0], up_viol[1], up_viol[2],
                       dn_viol[0], dn_viol[1], dn_viol[2]));
    foreach (hits[j, m]) if (hits[j][m] == 0) all_hit = 1'b0;
    tc.check(all_hit, {tag, "every master reaches every memory"},
             $sformatf("memory 0: %0d/%0d/%0d, 1: %0d/%0d/%0d, 2: %0d/%0d/%0d", hits[0][0],
                       hits[0][1], hits[0][2], hits[1][0], hits[1][1], hits[1][2], hits[2][0],
                       hits[2][1], hits[2][2]));
    tc.check((up_denied[0] > 0) && (up_denied[1] > 0) && (up_denied[DefaultSlv] == 0),
             {tag, "unmapped -> denied, or the default port on master 2"},
             $sformatf("%0d/%0d/%0d denied beats", up_denied[0], up_denied[1], up_denied[2]));
    tc.check((dn_a_cyc - up_a_cyc == NumCuts) && (up_d_cyc - dn_d_cyc == NumCuts),
             $sformatf("%ssingle Get on a quiet bus -> latency %0d per channel", tag, NumCuts),
             $sformatf("A %0d->%0d, D %0d->%0d (cycles)", up_a_cyc, dn_a_cyc, dn_d_cyc, up_d_cyc));
  endtask
endmodule
