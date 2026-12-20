// See LICENSE for license details.
// gpu_bridge: the Lumiere GPU's two AXI ports (atg_top) on the legend64 system.
//
//   registers  the SoC's register port in its memory form (legend64_soc dcsr_*: a doubleword with byte enables, `req'
//              held until `ack', `ack' until `req' has gone) to the GPU's 64-bit AXI slave, one access at a time;
//   memory     the GPU's AXI master, one 64-byte line to a burst of one beat, to the SoC's device port into the
//              cache (legend64_soc x_*, a doubleword at a time): so what the GPU and the processor see is one memory,
//              which the GPU's Linux driver counts on. The SD card host shares that port and goes first.
//
//   screen     what it has for the frame buffer, FB_BASE .. FB_BASE + 8 MiB - 1, to the display's own port
//              (video_periph.sv, the way the processor takes), since the display does not see what is in the cache;
//              gpu_fb_arb below shares that port between the two.
//
// The GPU's addresses are the processor's: main memory is BASE .. BASE + 2^MEM_BITS - 1. Anything else, and the last
// line of the frame buffer's range (the display's registers), is answered with a decode error and goes nowhere. Doublewords of a written line with no byte enabled are passed over.
// One line is moved at a time; a read and a write that both wait take turns.
`default_nettype none
module gpu_bridge #(
    parameter logic [63:0] BASE     = 64'h8000_0000,
    parameter int          MEM_BITS = 30,
    parameter logic [63:0] FB_BASE  = 64'h4080_0000
) (
    input  wire          clk,
    input  wire          rst,
    // the register port: word address within the GPU's 128 KiB
    input  wire          req,
    input  wire          we,
    input  wire  [14:0]  addr,
    input  wire  [7:0]   be,
    input  wire  [63:0]  wdata,
    output logic         ack,
    output logic [63:0]  rdata,
    // the GPU's register slave
    output logic [16:0]  s_awaddr,
    output logic         s_awvalid,
    input  wire          s_awready,
    output logic [63:0]  s_wdata,
    output logic [7:0]   s_wstrb,
    output logic         s_wvalid,
    input  wire          s_wready,
    input  wire          s_bvalid,
    output logic [16:0]  s_araddr,
    output logic         s_arvalid,
    input  wire          s_arready,
    input  wire  [63:0]  s_rdata,
    input  wire          s_rvalid,
    // the GPU's memory master (512 bits, bursts of one beat; s_bready and s_rready are 1)
    input  wire          m_awid,
    input  wire  [63:0]  m_awaddr,
    input  wire          m_awvalid,
    output wire          m_awready,
    input  wire  [511:0] m_wdata,
    input  wire  [63:0]  m_wstrb,
    input  wire          m_wvalid,
    output wire          m_wready,
    output logic         m_bid,
    output logic [1:0]   m_bresp,
    output logic         m_bvalid,
    input  wire          m_bready,
    input  wire          m_arid,
    input  wire  [63:0]  m_araddr,
    input  wire          m_arvalid,
    output wire          m_arready,
    output logic         m_rid,
    output logic [511:0] m_rdata,
    output logic [1:0]   m_rresp,
    output logic         m_rvalid,
    input  wire          m_rready,
    // the frame buffer's port: a doubleword, req held until ack, ack until req has gone
    output logic         fb_req,
    output wire          fb_we,
    output wire  [19:0]  fb_addr,
    output wire  [7:0]   fb_be,
    output wire  [63:0]  fb_wdata,
    input  wire          fb_ack,
    input  wire  [63:0]  fb_rdata,
    // the SD card host's use of the device port, passed through
    input  wire          sd_x_req,
    input  wire          sd_x_we,
    input  wire  [29:0]  sd_x_addr,
    input  wire  [63:0]  sd_x_wdata,
    input  wire  [7:0]   sd_x_be,
    output wire          sd_x_gnt,
    output wire          sd_x_rvalid,
    // the SoC's device port (a read's data, x_rdata, goes to both users as it is)
    output wire          x_req,
    output wire          x_we,
    output wire  [29:0]  x_addr,
    output wire  [63:0]  x_wdata,
    output wire  [7:0]   x_be,
    input  wire          x_gnt,
    input  wire          x_rvalid,
    input  wire  [63:0]  x_rdata
);
  // ------------------------------------------------------------------ registers
  logic rg_busy;
  always_ff @(posedge clk) begin
    if (rst) begin
      rg_busy <= 1'b0; ack <= 1'b0; s_awvalid <= 1'b0; s_wvalid <= 1'b0; s_arvalid <= 1'b0;
    end else begin
      if (!req) ack <= 1'b0;
      if (s_awready) s_awvalid <= 1'b0;
      if (s_wready)  s_wvalid  <= 1'b0;
      if (s_arready) s_arvalid <= 1'b0;
      if (req && !ack && !rg_busy) begin
        rg_busy   <= 1'b1;
        s_awvalid <= we; s_wvalid <= we; s_arvalid <= !we;
      end else if (rg_busy && (s_bvalid || s_rvalid)) begin
        rg_busy <= 1'b0; ack <= 1'b1;
      end
    end
    if (req && !ack && !rg_busy) begin
      s_awaddr <= {addr[14:1], 3'b000};
      s_wdata  <= wdata;
      s_wstrb  <= be;
      s_araddr <= {addr, 2'b00};      // an odd word is read alone (the slave gives it on both halves)
    end
    if (s_rvalid) rdata <= s_rdata;
  end

  // ------------------------------------------------------------------ memory
  // a read and a write each have a place to wait in
  logic         ar_v, aw_v, w_v, ar_id, aw_id, ar_ok, aw_ok, ar_fb, aw_fb, last_rd;
  logic [23:0]  ar_line, aw_line;
  logic [511:0] w_q;
  logic [63:0]  w_be;
  assign m_arready = !ar_v;
  assign m_awready = !aw_v;
  assign m_wready  = !w_v;
  function automatic logic in_mem(input logic [63:0] a); return a[63:MEM_BITS] == BASE[63:MEM_BITS]; endfunction

  function automatic logic in_fb(input logic [63:0] a); return a[63:23] == FB_BASE[63:23] && a[22:6] != '1; endfunction

  typedef enum logic [2:0] {IDLE, RD, RRESP, WR, BRESP} st_e;
  st_e        st;
  logic [3:0] n_req, n_got;             // doublewords asked for (or passed over), and read
  wire  [7:0] be_now  = w_be[{n_req[2:0], 3'b000}+:8];
  wire        to_fb   = st == WR ? aw_fb : ar_fb;
  wire        want    = !n_req[3] && (st == RD || (st == WR && be_now != 8'h00));
  wire        g_req   = want && !to_fb;
  wire        fb_end  = fb_req && fb_ack;
  assign fb_we    = st == WR;
  assign fb_addr  = {st == WR ? aw_line[16:0] : ar_line[16:0], n_req[2:0]};
  assign fb_be    = st == WR ? be_now : 8'h00;
  assign fb_wdata = w_q[{n_req[2:0], 6'b000000}+:64];
  wire        g_gnt   = x_gnt && !sd_x_req && g_req;
  logic       rd_sd;                    // whose the read on its way is
  assign x_req       = sd_x_req || g_req;
  assign x_we        = sd_x_req ? sd_x_we    : st == WR;
  assign x_addr      = sd_x_req ? sd_x_addr  : {st == WR ? aw_line : ar_line, n_req[2:0], 3'b000};
  assign x_wdata     = sd_x_req ? sd_x_wdata : w_q[{n_req[2:0], 6'b000000}+:64];
  assign x_be        = sd_x_req ? sd_x_be    : st == WR ? be_now : 8'hff;
  assign sd_x_gnt    = x_gnt && sd_x_req;
  assign sd_x_rvalid = x_rvalid && rd_sd;
  wire   g_rvalid    = x_rvalid && !rd_sd;
  always_ff @(posedge clk) if (x_req && x_gnt && !x_we) rd_sd <= sd_x_req;

  always_ff @(posedge clk) begin
    if (rst) begin
      st <= IDLE; ar_v <= 1'b0; aw_v <= 1'b0; w_v <= 1'b0; m_rvalid <= 1'b0; m_bvalid <= 1'b0; last_rd <= 1'b0; fb_req <= 1'b0;
    end else begin
      fb_req <= want && to_fb && !fb_ack;
      if (m_arvalid && m_arready) ar_v <= 1'b1;
      if (m_awvalid && m_awready) aw_v <= 1'b1;
      if (m_wvalid && m_wready)   w_v  <= 1'b1;
      case (st)
        IDLE: begin
          n_req <= '0; n_got <= '0;
          if (ar_v && !(aw_v && w_v && last_rd)) begin
            last_rd <= 1'b1; m_rid <= ar_id; m_rresp <= ar_ok || ar_fb ? 2'b00 : 2'b11;
            if (ar_ok || ar_fb) st <= RD;
            else begin st <= RRESP; m_rvalid <= 1'b1; end
          end else if (aw_v && w_v) begin
            last_rd <= 1'b0; m_bid <= aw_id; m_bresp <= aw_ok || aw_fb ? 2'b00 : 2'b11;
            if (aw_ok || aw_fb) st <= WR;
            else begin st <= BRESP; m_bvalid <= 1'b1; end
          end
        end
        RD: begin
          if (g_gnt || fb_end) n_req <= n_req + 4'd1;
          if (g_rvalid || fb_end) begin
            n_got <= n_got + 4'd1;
            if (n_got == 4'd7) begin st <= RRESP; m_rvalid <= 1'b1; end
          end
        end
        RRESP: if (m_rready) begin m_rvalid <= 1'b0; ar_v <= 1'b0; st <= IDLE; end
        WR: begin
          if (n_req[3]) begin st <= BRESP; m_bvalid <= 1'b1; end
          else if (g_gnt || fb_end || be_now == 8'h00) n_req <= n_req + 4'd1;
        end
        BRESP: if (m_bready) begin m_bvalid <= 1'b0; aw_v <= 1'b0; w_v <= 1'b0; st <= IDLE; end
        default: st <= IDLE;
      endcase
    end
    // (data: no reset)
    if (m_arready) begin ar_line <= m_araddr[29:6]; ar_id <= m_arid; ar_ok <= in_mem(m_araddr); ar_fb <= in_fb(m_araddr); end
    if (m_awready) begin aw_line <= m_awaddr[29:6]; aw_id <= m_awid; aw_ok <= in_mem(m_awaddr); aw_fb <= in_fb(m_awaddr); end
    if (m_wready)  begin w_q <= m_wdata; w_be <= m_wstrb; end
    if (st == RD && (g_rvalid || fb_end)) m_rdata[{n_got[2:0], 6'b000000}+:64] <= ar_fb ? fb_rdata : x_rdata;
  end
endmodule

// gpu_fb_arb: the processor (a) and the GPU (b) on the display's port, an access each in turn when both wait.
module gpu_fb_arb (
    input  wire clk, rst,
    input  wire a_req, b_req,
    output wire a_ack, b_ack,
    output wire req, sel_b,       // to the display: whose address and data it is to have
    input  wire ack
);
  typedef enum logic [1:0] {FREE, A, B} own_e;
  own_e own;
  logic last_b;
  assign req   = (own == A && a_req) || (own == B && b_req);
  assign sel_b = own == B;
  assign a_ack = own == A && ack;
  assign b_ack = own == B && ack;
  always_ff @(posedge clk)
    if (rst) begin own <= FREE; last_b <= 1'b0; end
    else case (own)
      FREE: if (a_req && !(b_req && !last_b)) begin own <= A; last_b <= 1'b0; end
            else if (b_req) begin own <= B; last_b <= 1'b1; end
      default: if (!req && !ack) own <= FREE;
    endcase
endmodule
`default_nettype wire
