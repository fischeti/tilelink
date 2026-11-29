// Copyright 2026 Tim Fischer
// SPDX-License-Identifier: Apache-2.0 WITH SHL-2.1

// SRAM-style memory model for testbenches. Grants requests at random and answers every granted
// request with one `rvalid_o`, in order, after 1..`MaxLatency` cycles. Reads and writes happen at
// the grant. With `ideal_i`, it grants every cycle and answers after one cycle.

module mem_model #(
  parameter int unsigned AddrWidth  = 32,
  parameter int unsigned DataBytes  = 4,
  parameter int unsigned GntPct     = 60, // % of cycles with `gnt_o` high
  parameter int unsigned MaxLatency = 4
) (
  input  logic clk_i,
  input  logic rst_ni,
  input  logic ideal_i,
  input  logic req_i,
  output logic gnt_o,
  input  logic [AddrWidth-1:0] addr_i,
  input  logic we_i,
  input  logic [8*DataBytes-1:0] wdata_i,
  input  logic [DataBytes-1:0]   be_i,
  output logic rvalid_o,
  output logic [8*DataBytes-1:0] rdata_o
);
  typedef logic [AddrWidth-1:0] addr_t;
  typedef logic [8*DataBytes-1:0] data_t;
  typedef struct {
    data_t       data;
    int unsigned due; // cycle in which it is answered
  } rsp_t;

  // Memory, one entry per byte. Only the process below reads and writes it.
  logic [7:0] mem[addr_t];
  function automatic logic [7:0] rd_byte(input addr_t a);
    return mem.exists(a) ? mem[a] : 8'h00;
  endfunction
  function automatic void wr_byte(input addr_t a, input logic [7:0] v);
    mem[a] = v;
  endfunction

  rsp_t        rsp_q[$];
  int unsigned cyc, last_due;
  logic        gnt_q;

  assign gnt_o = ideal_i || gnt_q;

  initial forever @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      rsp_q.delete();
      cyc      <= 0;
      last_due <= 0;
      gnt_q    <= 1'b0;
      rvalid_o <= 1'b0;
      rdata_o  <= '0;
    end else begin
      automatic int unsigned due = last_due;
      if (req_i && gnt_o) begin
        automatic data_t rd = '0;
        for (int unsigned b = 0; b < DataBytes; b++) begin
          if (we_i && be_i[b]) wr_byte(addr_i + addr_t'(b), wdata_i[8*b +: 8]);
          rd[8*b +: 8] = rd_byte(addr_i + addr_t'(b));
        end
        // In order and at most one response per cycle.
        due = cyc + (ideal_i ? 0 : $urandom_range(0, MaxLatency - 1));
        if ((rsp_q.size() > 0) && (due <= last_due)) due = last_due + 1;
        rsp_q.push_back('{data: rd, due: due});
      end
      if ((rsp_q.size() > 0) && (rsp_q[0].due <= cyc)) begin
        rvalid_o <= 1'b1;
        rdata_o  <= rsp_q[0].data;
        void'(rsp_q.pop_front());
      end else begin
        rvalid_o <= 1'b0;
      end
      cyc      <= cyc + 1;
      last_due <= due;
      gnt_q    <= ($urandom_range(1, 100) <= GntPct);
    end
  end
endmodule
