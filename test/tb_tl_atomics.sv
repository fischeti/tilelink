// Test for `tl_atomics`, once per swept `DataWidth` (bytes) and with or without bursts, in front of
// an out-of-order `tl_sim_mem` that has no atomics.
//   * A random master sends every TL-UH opcode, 4 in flight, with random parameters and data: the
//     scoreboard checks every atomic's old value and the memory after it, Get and Put bursts pass
//     through, an atomic larger than a beat comes back denied, and only Get and Put reach the
//     memory.
//   * No other request reaches the memory between an atomic's Get and Put, and no Put is in flight
//     when an atomic starts. Earlier Gets may be, and some are.
//   * Denials: a second adapter on `tl_err_slv`. Every response is denied except the HintAcks
//     answered here, and a denied Get skips its Put.
//   * Directed: the sign of MIN/MAX, unsigned MINU/MAXU, and an add that must not carry into the
//     next byte lane.
`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

(* astli_test *)
module tb_tl_atomics;
  import tl_pkg::*;
  import tl_test_pkg::*;

  (* astli_sweep = "4, 8" *)
  parameter int unsigned DataWidth = 4;
  // 1: bursts of up to 32 bytes. 0: one beat per message, so the memory side is TL-UL.
  (* astli_sweep = "0, 1" *)
  parameter bit Bursts = 1'b0;

  localparam tl_cfg_t Cfg    = tl_uh_cfg(.data_width(DataWidth), .size_width(3), .mst_width(2),
                                         .max_size(Bursts ? 5 : $clog2(DataWidth)));
  localparam tl_cfg_t MstCfg = tl_atomics_cfg(Cfg);
  `TL_TYPEDEF_ALL(tl, Cfg)
  `TL_TYPEDEF_ALL(mst, MstCfg)

  localparam time         TA   = 2ns; // drive delay
  localparam time         TT   = 8ns; // sample delay
  localparam int unsigned NTxn = 1000;

  logic clk, rst_n;
  // 10 ns clock; a run that hangs fails after 1000000 cycles.
  chl_tb_clk_rst #(
    .ResetCycles(4),
    .MaxCycles  (1000000)
  ) i_clk_rst (
    .clk_o (clk),
    .rst_no(rst_n)
  );

  // ------------------------------------------------------------------------------------------------
  // Master -> DUT -> tl_sim_mem
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(Cfg)
  ) bus (
    .clk_i(clk)
  );

  tl_req_t  up_req;
  tl_rsp_t  up_rsp;
  mst_req_t dn_req;
  mst_rsp_t dn_rsp;
  `TL_ASSIGN_TO_REQ(up_req, bus)
  `TL_ASSIGN_FROM_RESP(bus, up_rsp)

  tl_atomics #(
    .Cfg(Cfg)
  ) i_dut (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(up_req),
    .slv_rsp_o(up_rsp),
    .mst_req_o(dn_req),
    .mst_rsp_i(dn_rsp)
  );

  tl_sim_mem #(
    .Cfg           (MstCfg),
    .MaxOutstanding(4),
    .OutOfOrder    (1'b1),
    .MaxStall      (3)
  ) i_mem (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .inject_i(1'b0),
    .req_i   (dn_req),
    .rsp_o   (dn_rsp)
  );

  // Fatal(0) so the test can count violations. The memory side is TL-UL: an atomic or Intent there
  // is a violation.
  tl_assert #(
    .Cfg  (Cfg),
    .Fatal(1'b0)
  ) i_chk_up (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(up_req),
    .tl_rsp_i(up_rsp)
  );
  tl_assert #(
    .Cfg  (MstCfg),
    .Fatal(1'b0)
  ) i_chk_dn (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(dn_req),
    .tl_rsp_i(dn_rsp)
  );

  // Requests by opcode on the master side. On the memory side, by message: Gets and Puts in flight,
  // requests that arrive while an atomic's Get or Put is in flight or start one while a Put is, and
  // atomics' Gets and Puts sent while an earlier Get is in flight.
  int unsigned n_op[8];
  int unsigned n_dn_local;                 // atomics and Intents that reached a slave
  int unsigned n_up_denied;                // denied responses to the master on the memory path
  int unsigned dn_gets, dn_puts, n_overlap, n_past_get;
  bit          rmw;                        // an atomic's Get or Put is in flight
  logic [Cfg.MstWidth-1:0] rmw_src;
  bit          up_atomic[2**Cfg.MstWidth]; // this source's request on the master side is an atomic
  int unsigned dn_a_left, dn_d_left;       // beats left of the memory side's A and D messages
  initial forever @(posedge clk) begin
    if (rst_n) begin
      if (up_req.a_valid && up_rsp.a_ready) begin
        n_op[up_req.a.opcode]++;
        up_atomic[up_req.a.source] = a_opcode_is_atomic(up_req.a.opcode);
      end
      if (dn_rsp.d_valid && dn_req.d_ready) begin
        if (dn_d_left == 0) dn_d_left = tl_num_beats(
            d_opcode_has_data(dn_rsp.d.opcode), int'(dn_rsp.d.size), MstCfg.DataWidth
        );
        dn_d_left--;
        if (dn_d_left == 0) begin
          if (d_opcode_has_data(dn_rsp.d.opcode)) dn_gets--;
          else dn_puts--;
          if (rmw && (dn_rsp.d.source == rmw_src)) rmw = 1'b0;
        end
      end
      if (up_rsp.d_valid && up_req.d_ready && up_rsp.d.denied) n_up_denied++;
      if (dn_req.a_valid &&
          dn_rsp.a_ready &&
          (a_opcode_is_atomic(dn_req.a.opcode) || (dn_req.a.opcode == Intent))) n_dn_local++;
      if (dn_req.a_valid && dn_rsp.a_ready && (dn_a_left == 0)) begin
        // A new message. An atomic's Get or Put carries the atomic's source.
        if (rmw || (up_atomic[dn_req.a.source] && (dn_puts != 0))) n_overlap++;
        if (up_atomic[dn_req.a.source]) begin
          if (dn_gets != 0) n_past_get++;
          rmw     = 1'b1;
          rmw_src = dn_req.a.source;
        end
        if (a_opcode_has_data(dn_req.a.opcode)) dn_puts++;
        else dn_gets++;
        dn_a_left = tl_num_beats(a_opcode_has_data(dn_req.a.opcode), int'(dn_req.a.size),
                                 MstCfg.DataWidth);
      end
      if (dn_req.a_valid && dn_rsp.a_ready) dn_a_left--;
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Denials: master -> DUT -> tl_err_slv
  // ------------------------------------------------------------------------------------------------

  tl_if #(
    .Cfg(Cfg)
  ) err_bus (
    .clk_i(clk)
  );

  tl_req_t  e_up_req;
  tl_rsp_t  e_up_rsp;
  mst_req_t e_dn_req;
  mst_rsp_t e_dn_rsp;
  `TL_ASSIGN_TO_REQ(e_up_req, err_bus)
  `TL_ASSIGN_FROM_RESP(err_bus, e_up_rsp)

  tl_atomics #(
    .Cfg(Cfg)
  ) i_dut_err (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(e_up_req),
    .slv_rsp_o(e_up_rsp),
    .mst_req_o(e_dn_req),
    .mst_rsp_i(e_dn_rsp)
  );

  tl_err_slv #(
    .Cfg(MstCfg)
  ) i_err (
    .clk_i    (clk),
    .rst_ni   (rst_n),
    .slv_req_i(e_dn_req),
    .slv_rsp_o(e_dn_rsp)
  );

  tl_assert #(
    .Cfg  (Cfg),
    .Fatal(1'b0)
  ) i_chk_e_up (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(e_up_req),
    .tl_rsp_i(e_up_rsp)
  );
  tl_assert #(
    .Cfg  (MstCfg),
    .Fatal(1'b0)
  ) i_chk_e_dn (
    .clk_i   (clk),
    .rst_ni  (rst_n),
    .tl_req_i(e_dn_req),
    .tl_rsp_i(e_dn_rsp)
  );

  // Responses that are denied otherwise than expected (only HintAcks are not), and Puts: on the
  // master side and on the error slave's.
  int unsigned e_bad_deny, e_up_puts, e_dn_puts;
  initial forever @(posedge clk) begin
    if (rst_n) begin
      if (e_up_rsp.d_valid &&
          e_up_req.d_ready &&
          (e_up_rsp.d.denied != (e_up_rsp.d.opcode != HintAck))) e_bad_deny++;
      if (e_up_req.a_valid &&
          e_up_rsp.a_ready &&
          a_opcode_has_data(e_up_req.a.opcode) &&
          !a_opcode_is_atomic(e_up_req.a.opcode)) e_up_puts++;
      if (e_dn_req.a_valid &&
          e_dn_rsp.a_ready &&
          (a_opcode_is_atomic(e_dn_req.a.opcode) || (e_dn_req.a.opcode == Intent))) n_dn_local++;
      if (e_dn_req.a_valid && e_dn_rsp.a_ready && a_opcode_has_data(e_dn_req.a.opcode)) e_dn_puts++;
    end
  end

  // ------------------------------------------------------------------------------------------------
  // Agents
  // ------------------------------------------------------------------------------------------------

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  // Every opcode; a small range (64 bytes, 256 with bursts) makes atomics hit earlier writes; no
  // overlap in flight.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .AddrSpaceBytes(Bursts ? 256 : 64), .MaxOutstanding(4),
                           .NoAddrOverlap(1'b1), .MaxDStall(2)) master_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  typedef tl_scoreboard #(.Cfg(Cfg)) base_sb_t;

  // An atomic larger than a beat is denied.
  class scoreboard_t extends base_sb_t;
    function new(mailbox #(a_beat_t) a_mbx, mailbox #(d_beat_t) d_mbx);
      super.new(a_mbx, d_mbx);
    endfunction
    virtual function bit expect_denied(input a_beat_t a0);
      return a_opcode_is_atomic(a0.opcode) && (int'(a0.size) > $clog2(DataWidth));
    endfunction
  endclass

  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;
  master_t            mst, err_mst;
  monitor_t           mon;
  scoreboard_t        sb;

  /// Send one request and wait for its response; the scoreboard checks it.
  task automatic send(
    input a_opcode_e   op,
    input logic [2:0]  param,
    input int unsigned size,
    input tl_addr_t    addr,
    input logic [63:0] value
  );
    automatic a_beat_t     b = new;
    automatic int unsigned off = addr % DataWidth;
    b.opcode  = op;
    b.param   = param;
    b.size    = tl_size_t'(size);
    b.source  = '0;
    b.address = addr;
    b.mask    = '0;
    b.data    = '0;
    for (int unsigned i = 0; i < (1 << size); i++) begin
      b.mask[off+i]          = 1'b1;
      b.data[8*(off+i) +: 8] = value[8*i +: 8];
    end
    mst.send_directed(b);
  endtask

  initial begin
    a_mbx   = new();
    d_mbx   = new();
    mst     = new(bus);
    err_mst = new(err_bus);
    mon     = new(bus, a_mbx, d_mbx);
    sb      = new(a_mbx, d_mbx);
    mst.reset(); // idle before reset ends, so no `valid` is X
    err_mst.reset();
    wait (rst_n);
    @(posedge clk);

    mon.monitor();
    fork
      sb.run();
    join_none
    ;

    // ---- random traffic ----
    fork
      mst.run(NTxn); // returns after the last response
      err_mst.run(NTxn);
    join
    repeat (20) @(posedge clk);

    // ---- directed: each line is checked by the scoreboard ----
    mst.max_d_stall = 0;
    // MAX of 0x8000_0000 and 1: signed picks 1, unsigned 0x8000_0000.
    send(PutFullData, 0, 2, 'h100, 64'h8000_0000);
    send(ArithmeticData, ArithMax, 2, 'h100, 64'h1);
    send(Get, 0, 2, 'h100, 0);
    send(PutFullData, 0, 2, 'h100, 64'h8000_0000);
    send(ArithmeticData, ArithMaxU, 2, 'h100, 64'h1);
    send(Get, 0, 2, 'h100, 0);
    // MIN of 5 and -5 (16 bits, upper half): signed picks -5, unsigned 5.
    send(PutFullData, 0, 2, 'h104, 64'h0005_0000);
    send(ArithmeticData, ArithMin, 1, 'h106, 64'hfffb);
    send(Get, 0, 2, 'h104, 0);
    send(PutFullData, 0, 2, 'h104, 64'h0005_0000);
    send(ArithmeticData, ArithMinU, 1, 'h106, 64'hfffb);
    send(Get, 0, 2, 'h104, 0);
    // 0xff + 1 in byte lane 1 wraps to 0 and leaves lane 2 alone.
    send(PutFullData, 0, 2, 'h108, 64'h0011_ff22);
    send(ArithmeticData, ArithAdd, 0, 'h109, 64'h1);
    send(Get, 0, 2, 'h108, 0);
    send(LogicalData, LogicSwap, 2, 'h108, 64'hcafe_f00d);
    send(Get, 0, 2, 'h108, 0);
    repeat (5) @(posedge clk);

    assert ((sb.n_errors == 0) && (sb.n_pending() == 0) && (sb.n_msgs == NTxn + 17))
      else $error("scoreboard: %0d messages checked, %0d errors, %0d pending", sb.n_msgs,
                  sb.n_errors, sb.n_pending());
    assert ((i_chk_up.n_violations == 0) && (i_chk_dn.n_violations == 0))
      else $error("checkers: %0d master side, %0d memory side (TL-UL)", i_chk_up.n_violations,
                  i_chk_dn.n_violations);
    assert ((n_op[ArithmeticData] > 0) && (n_op[LogicalData] > 0) && (n_op[Intent] > 0))
      else $error("not every opcode sent: Arith %0d, Logic %0d, Intent %0d", n_op[ArithmeticData],
                  n_op[LogicalData], n_op[Intent]);
    assert ((i_chk_e_up.n_violations == 0) && (i_chk_e_dn.n_violations == 0))
      else $error("denials: checkers %0d master side, %0d slave side", i_chk_e_up.n_violations,
                  i_chk_e_dn.n_violations);
    assert ((e_bad_deny == 0) && (e_dn_puts == e_up_puts))
      else $error("denials: %0d responses denied wrongly, %0d Puts reached the error slave for %0d",
                  e_bad_deny, e_dn_puts, e_up_puts);
    assert (n_dn_local == 0) else $error("%0d atomics or Intents reached a slave", n_dn_local);
    assert (!Bursts || (n_up_denied > 0)) else $error("no atomic larger than a beat was denied");
    assert (n_overlap == 0)
      else $error("%0d requests reached the memory during an atomic or started one past a Put",
                  n_overlap);
    assert (n_past_get > 0) else $error("no atomic was sent while a Get was in flight");

    $finish;
  end
endmodule
