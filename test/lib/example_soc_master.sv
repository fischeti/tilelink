// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// One master of `example_soc` for tb_example_soc: a random master with a monitor and a scoreboard.
// Master `Idx` owns 1 KiB at `Idx * 0x400` in each region below, so the masters' scoreboards do
// not share bytes. Its 8 KiB window maps in 1 KiB blocks: two to main memory, two to the
// scratchpad, one to each peripheral and to the disabled one, and one split into a hole in the
// peripheral window and a hole in the address map.
//
// The scoreboard expects denied responses for the disabled peripheral, the holes, and atomics
// larger than the peripherals' bus, but no denied Intent in the peripheral window: `tl_uh_to_ul`
// answers those. It counts requests per region.

`include "tilelink/typedef.svh"
`include "tilelink/assign.svh"

module example_soc_master
  import tl_pkg::*;
  import tl_test_pkg::*;
  import example_soc_pkg::*;
#(
  parameter  tl_cfg_t     Cfg           = TlDefaultCfg,
  parameter  int unsigned Idx           = 0,
  parameter  time         TA            = 2ns, // drive delay
  parameter  time         TT            = 8ns, // sample delay
  parameter  int unsigned MaxBurstBeats = 4,
  parameter  int unsigned NTxn          = 100,
  localparam int unsigned NumRegions    = 7,
  localparam type         req_t         = `TL_REQ_T(Cfg),
  localparam type         rsp_t         = `TL_RSP_T(Cfg)
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  output req_t        req_o,
  input  rsp_t        rsp_i,
  /// Set once all `NTxn` responses are in; the counts below are final then.
  output logic        done_o,
  output int unsigned n_msgs_o,
  output int unsigned n_errors_o,
  output int unsigned n_pending_o,
  output int unsigned hits_o[NumRegions]
);
  `TL_TYPEDEF_FIELDS_ANON_T(Cfg)

  typedef enum int unsigned {
    RegMem        = 0,
    RegSpm        = 1,
    RegPeriph0    = 2,
    RegPeriph1    = 3,
    RegPeriphOff  = 4,
    RegPeriphHole = 5,
    RegHole       = 6
  } region_e;

  localparam addr_t Slice    = addr_t'(Idx * 'h400);
  localparam addr_t HoleBase = 32'h4000_0000;

  typedef tl_a_beat #(.Cfg(Cfg)) a_beat_t;
  typedef tl_d_beat #(.Cfg(Cfg)) d_beat_t;
  typedef tl_monitor #(.Cfg(Cfg), .TA(TA), .TT(TT)) monitor_t;
  // No two requests in flight overlap, so the scoreboard can predict every read.
  typedef tl_rand_master #(.Cfg(Cfg), .TA(TA), .TT(TT), .MaxBurstBeats(MaxBurstBeats),
                           .AddrSpaceBytes('h2000), .MaxOutstanding(4), .NoAddrOverlap(1'b1),
                           .MaxDStall(2)) rand_master_t;

  class soc_master extends rand_master_t;
    function new(virtual tl_if #(.Cfg(Cfg)) tl);
      super.new(tl);
    endfunction

    virtual function addr_t map_addr(input addr_t addr);
      addr_t off = addr & addr_t'('h3ff);
      case (addr[12:10])
        3'd0: return MemBase + Slice + off;
        3'd1: return MemBase + MemSize / 2 + Slice + off;
        3'd2: return SpmBase + Slice + off;
        3'd3: return SpmBase + SpmSize / 2 + Slice + off;
        3'd4: return PeriphBase + Slice + off;
        3'd5: return PeriphBase + PeriphSize + Slice + off;
        3'd6: return PeriphBase + 2 * PeriphSize + Slice + off;
        default: begin
          addr_t base = off[9] ? (PeriphBase + PeriphWinSize / 2) : HoleBase;
          return base + Slice + (off & addr_t'('h1ff));
        end
      endcase
    endfunction
  endclass

  class soc_scoreboard extends tl_scoreboard #(.Cfg(Cfg));
    int unsigned hits[NumRegions];

    function new(mailbox #(a_beat_t) a_mbx, mailbox #(d_beat_t) d_mbx);
      super.new(a_mbx, d_mbx);
    endfunction

    function automatic region_e region(input addr_t a);
      if ((a >= MemBase) && (a < MemBase + MemSize)) return RegMem;
      if ((a >= SpmBase) && (a < SpmBase + SpmSize)) return RegSpm;
      if ((a >= PeriphBase) && (a < PeriphBase + PeriphWinSize)) begin
        case ((a - PeriphBase) / PeriphSize)
          0: return RegPeriph0;
          1: return RegPeriph1;
          2: return RegPeriphOff;
          default: return RegPeriphHole;
        endcase
      end
      return RegHole;
    endfunction

    virtual function bit expect_denied(input a_beat_t a0);
      region_e r = region(a0.address);
      bit      periph = (r == RegPeriph0) || (r == RegPeriph1);
      bit      periph_win = (r >= RegPeriph0) && (r <= RegPeriphHole);
      hits[r]++;
      if (periph_win && (a0.opcode == Intent)) return 1'b0; // `tl_uh_to_ul` answers it
      return (r >= RegPeriphOff) ||
             (periph && a_opcode_is_atomic(a0.opcode) && (a0.size > PeriphPortCfg.MaxSize));
    endfunction
  endclass

  tl_if #(
    .Cfg(Cfg)
  ) bus (
    .clk_i
  );

  `TL_ASSIGN_TO_REQ(req_o, bus)
  `TL_ASSIGN_FROM_RESP(bus, rsp_i)

  mailbox #(a_beat_t) a_mbx;
  mailbox #(d_beat_t) d_mbx;
  soc_master          mst;
  monitor_t           mon;
  soc_scoreboard      sb;

  initial begin
    done_o = 1'b0;
    a_mbx  = new();
    d_mbx  = new();
    mst    = new(bus);
    mon    = new(bus, a_mbx, d_mbx);
    sb     = new(a_mbx, d_mbx);
    mst.reset(); // idle before reset ends, so no `valid` is X
    @(posedge rst_ni);
    @(posedge clk_i);

    mon.monitor();
    fork
      sb.run();
    join_none
    ;
    mst.run(NTxn); // returns after the last response
    repeat (20) @(posedge clk_i);

    n_msgs_o    = sb.n_msgs;
    n_errors_o  = sb.n_errors;
    n_pending_o = sb.n_pending();
    hits_o      = sb.hits;
    done_o      = 1'b1;
  end
endmodule
