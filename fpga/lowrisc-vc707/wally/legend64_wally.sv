// SPDX-License-Identifier: Apache-2.0
// CORE-V Wally (openhwgroup/cvw, wallypipelinedcore with its own caches, TLBs and PMP) in the place of legend64:
// a module of legend64's name, parameters and ports, to be read instead of legend64's rtl/legend64*.sv, so that
// legend64_soc and everything round it is what it is with legend64.
//
// Wally's one AHB master becomes requests on legend64's data port. The instruction port is not used: Wally
// fetches through the same bus. Each AHB transfer is one request (a line of Wally's caches is eight of them,
// which legend_cache, now a second-level cache behind Wally's two of 16 KiB, answers one a cycle or two).
//
//   address phase (HREADY high, HTRANS[1])   the address, direction and size are kept
//   data phase                               dmem_req until dmem_gnt; a write is then done (HREADY in the
//                                            cycle of the grant); a read waits for dmem_rvalid and HREADY
//                                            is high in that cycle, the data going straight to Wally
//
// REG_RDATA = 1 puts a register between dmem_rdata and Wally (a cycle more for every read transfer).
//
// What Wally does not see here that legend64 does: the second (linked) data access and the wide instruction
// port, so the system must be built with DUAL_ISSUE = 0. The parameters are legend64's and are not used.
`include "config.vh"

module legend64 import cvw::*; #(
    parameter bit          MUL_INREG = 1'b1,
    parameter logic [63:0] RESET_PC = 64'h0000_0000_0001_0000,   // Wally's is RESET_VECTOR of its configuration
    parameter int unsigned BHT_BITS = 9,
    parameter int          TLB_ENTRIES = 8,
    parameter bit          DUAL_ISSUE = 1'b0,
    parameter bit          LATE_ALU   = 1'b1,
    parameter bit          LINKED_MEM = 1'b1,
    parameter bit          RVV = 1'b0,
    parameter int          VLEN = 128,
    parameter bit          REG_RDATA = 1'b0
) (
    input  logic        clk,
    input  logic        rst_n,

    output logic        imem_req,
    output logic [63:0] imem_addr,
    input  logic        imem_gnt,
    input  logic        imem_rvalid,
    input  logic [63:0] imem_rdata,
    input  logic        imem_short,

    output logic        dmem_req,
    output logic        dmem_we,
    output logic [63:0] dmem_addr,
    output logic [63:0] dmem_wdata,
    output logic [7:0]  dmem_be,
    input  logic        dmem_gnt,
    input  logic        dmem_rvalid,
    input  logic [63:0] dmem_rdata,
    output logic        dmem2_req,
    output logic        dmem2_we,
    output logic [5:0]  dmem2_off,
    output logic [63:0] dmem2_wdata,
    output logic [7:0]  dmem2_be,
    output logic        dmem2_ram,
    input  logic        dmem2_gnt,
    input  logic [63:0] dmem2_rdata,

    input  logic        irq_m_ext,
    input  logic        irq_m_timer,
    input  logic        irq_m_soft,
    input  logic        irq_s_ext,
    input  logic [63:0] time_i,

    output logic        tr_valid,
    output logic [63:0] tr_pc,
    output logic [31:0] tr_insn,
    output logic        tr_wen,
    output logic        tr_fwen,
    output logic [4:0]  tr_rd,
    output logic [63:0] tr_wdata,
    output logic        tr2_valid,
    output logic [63:0] tr2_pc,
    output logic [31:0] tr2_insn,
    output logic        tr2_wen,
    output logic [4:0]  tr2_rd,
    output logic [63:0] tr2_wdata,
    output logic        tr_trap,
    output logic        tr_trap_late,
    output logic [63:0] tr_cause,
    output logic [63:0] tr_epc,
    output logic [63:0] tr_tval
);
  `include "parameter-defs.vh"

  logic [P.AHBW-1:0]    HRDATA, HWDATA;
  logic                 HREADY, HCLK, HRESETn, HWRITE, HMASTLOCK;
  logic [P.PA_BITS-1:0] HADDR;
  logic [P.XLEN/8-1:0]  HWSTRB;
  logic [2:0]           HSIZE, HBURST;
  logic [3:0]           HPROT;
  logic [1:0]           HTRANS;

  wallypipelinedcore #(P) core (
      .clk, .reset(!rst_n),
      .MTimerInt(irq_m_timer), .MExtInt(irq_m_ext), .SExtInt(irq_s_ext), .MSwInt(irq_m_soft), .MTIME_CLINT(time_i),
      .HRDATA, .HREADY, .HRESP(1'b0), .HCLK, .HRESETn,
      .HADDR, .HWDATA, .HWSTRB, .HWRITE, .HSIZE, .HBURST, .HPROT, .HTRANS, .HMASTLOCK,
      .ExternalStall(1'b0)
  );

  // ------------------------------------------------------------------ AHB to legend64's data port
  typedef enum logic [1:0] {S_IDLE, S_REQ, S_WAIT, S_RESP} state_t;
  state_t      st;
  logic [63:0] a_addr, r_q;
  logic        a_we;
  logic        take;        // an address phase is taken in this cycle

  assign take = HREADY && HTRANS[1];
  always_comb begin
    case (st)
      S_IDLE:  HREADY = 1'b1;
      S_REQ:   HREADY = a_we && dmem_gnt;
      S_WAIT:  HREADY = !REG_RDATA && dmem_rvalid;
      default: HREADY = 1'b1;   // S_RESP
    endcase
  end
  assign HRDATA = REG_RDATA ? r_q : dmem_rdata;

  always_ff @(posedge clk) begin
    if (!rst_n) begin
      st <= S_IDLE; a_addr <= '0; a_we <= 1'b0; r_q <= '0;
    end else begin
      case (st)
        S_REQ:  if (dmem_gnt && !a_we) st <= S_WAIT;
        S_WAIT: if (dmem_rvalid) begin r_q <= dmem_rdata; st <= S_RESP; end
        default: ;
      endcase
      if (HREADY) st <= S_IDLE;
      if (take) begin
        st <= S_REQ; a_addr <= 64'(HADDR); a_we <= HWRITE;
      end
    end
  end

  assign dmem_req   = st == S_REQ;
  assign dmem_we    = a_we;
  assign dmem_addr  = a_addr;
  assign dmem_wdata = HWDATA;                   // steady through the data phase
  assign dmem_be    = a_we ? HWSTRB : 8'h00;    // as legend64: none for a read

  assign imem_req = 1'b0;
  assign imem_addr = '0;
  assign dmem2_req = 1'b0;
  assign dmem2_we = 1'b0;
  assign dmem2_off = '0;
  assign dmem2_wdata = '0;
  assign dmem2_be = '0;
  assign dmem2_ram = 1'b0;

  // legend64's trace port is not driven (no lockstep runs of this core here)
  assign tr_valid = 1'b0;  assign tr_pc = '0;  assign tr_insn = '0;  assign tr_wen = 1'b0;  assign tr_fwen = 1'b0;
  assign tr_rd = '0;       assign tr_wdata = '0;
  assign tr2_valid = 1'b0; assign tr2_pc = '0; assign tr2_insn = '0; assign tr2_wen = 1'b0; assign tr2_rd = '0;
  assign tr2_wdata = '0;
  assign tr_trap = 1'b0;   assign tr_trap_late = 1'b0; assign tr_cause = '0; assign tr_epc = '0; assign tr_tval = '0;

`ifndef SYNTHESIS
  // what legend64's testbenches read in the core by name
  logic [63:0] ir_pc, minstret;
  logic [1:0]  priv;
  logic        satp_sv39, mstatus_sie, mstatus_mie, mie_stie, mip_stip, mie_mtie, mie_seie;
  assign ir_pc = core.PCM;
  assign priv  = core.PrivilegeModeW;
  assign satp_sv39 = core.SATP_REGW[63:60] != 4'd0;
  assign {mstatus_sie, mstatus_mie, mie_stie, mip_stip, mie_mtie, mie_seie} = '0;
  always_ff @(posedge clk) if (!rst_n) minstret <= '0; else if (core.InstrValidM && !core.StallW && !core.FlushW) minstret <= minstret + 64'd1;
`endif
endmodule
