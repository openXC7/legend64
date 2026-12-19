// See LICENSE for license details.
// ddr_share: two users of one LiteDRAM native port (512-bit data: a 64-byte line of memory to a command).
//   a: the cache's line adapter (litedram_line_adapter), which has the port to itself in legend64's own system;
//   b: the display (fb_ddr.sv), which reads the picture's lines from the memory and writes what is drawn.
// A command of a's goes before one of b's whenever both wait: the processor's misses do not queue behind the
// picture, and the picture has the cycles between them, which are nearly all of them. b cannot be starved: a
// has at most one read on its way and waits for it before its next.
// The controller answers reads in the order of their commands and takes write data in the order of the write
// commands; two short queues here remember whose each is. A user's write data is offered to the controller only
// once its command has gone.
// `cfg' (from the display's registers, for finding faults; 0: as above): with bit 4, reads and writes are kept
// apart -- a read is not sent while a write's data is still to be given or for cfg[3:0] clocks after, nor a
// write while a read is on its way or for as many clocks after its data -- so the memory sees what it does
// with the cache alone, one kind of thing at a time.
`default_nettype none
module ddr_share #(
    parameter int unsigned DEPTH_LOG2 = 5       // commands on their way at once, each kind
) (
    input  wire         clk,
    input  wire         rst,
    input  wire [7:0]   cfg,
    input  wire         a_cmd_valid, a_cmd_we,
    input  wire [23:0]  a_cmd_addr,
    output wire         a_cmd_ready,
    input  wire         a_wd_valid,
    input  wire [511:0] a_wd_data,
    input  wire [63:0]  a_wd_we,
    output wire         a_wd_ready,
    output wire         a_rd_valid,
    input  wire         b_cmd_valid, b_cmd_we,
    input  wire [23:0]  b_cmd_addr,
    output wire         b_cmd_ready,
    input  wire         b_wd_valid,
    input  wire [511:0] b_wd_data,
    input  wire [63:0]  b_wd_we,
    output wire         b_wd_ready,
    output wire         b_rd_valid,
    // the controller (the read data goes to both users as it is: m_rd_data)
    output wire         m_cmd_valid, m_cmd_we,
    output wire [23:0]  m_cmd_addr,
    input  wire         m_cmd_ready,
    output wire         m_wd_valid,
    output wire [511:0] m_wd_data,
    output wire [63:0]  m_wd_we,
    input  wire         m_wd_ready,
    input  wire         m_rd_valid
);
  localparam int unsigned N = 1 << DEPTH_LOG2;
  reg  [N-1:0]          rq, wq;                 // whose: 1 is b's
  reg  [DEPTH_LOG2:0]   r_n, w_n;               // how many wait
  reg  [DEPTH_LOG2-1:0] r_in, r_out, w_in, w_out;
  wire sel_b    = !a_cmd_valid;
  wire we       = sel_b ? b_cmd_we : a_cmd_we;
  reg  [3:0] gap_r, gap_w;                    // clocks since the last read's data, the last write's
  wire apart_ok = !cfg[4] || (we ? r_n == 0 && gap_r == 0 : w_n == 0 && gap_w == 0);
  wire room     = (we ? w_n != N : r_n != N) && apart_ok;
  assign m_cmd_valid = (a_cmd_valid || b_cmd_valid) && room;
  assign m_cmd_we    = we;
  assign m_cmd_addr  = sel_b ? b_cmd_addr : a_cmd_addr;
  assign a_cmd_ready = m_cmd_ready && room;
  assign b_cmd_ready = m_cmd_ready && room && sel_b;
  wire fire     = m_cmd_valid && m_cmd_ready;
  // reads
  assign a_rd_valid = m_rd_valid && !rq[r_out];
  assign b_rd_valid = m_rd_valid && rq[r_out];
  // write data: the oldest write command's user
  wire w_b      = wq[w_out];
  wire w_any    = w_n != 0;
  assign m_wd_valid = w_any && (w_b ? b_wd_valid : a_wd_valid);
  assign m_wd_data  = w_b ? b_wd_data : a_wd_data;
  assign m_wd_we    = w_b ? b_wd_we : a_wd_we;
  assign a_wd_ready = w_any && !w_b && m_wd_ready;
  assign b_wd_ready = w_any && w_b && m_wd_ready;
  wire wd_fire  = m_wd_valid && m_wd_ready;
  always @(posedge clk)
    if (rst) begin r_n <= 0; w_n <= 0; r_in <= 0; r_out <= 0; w_in <= 0; w_out <= 0; gap_r <= 0; gap_w <= 0; end
    else begin
      gap_r <= m_rd_valid ? cfg[3:0] : gap_r != 0 ? gap_r - 4'd1 : 4'd0;
      gap_w <= wd_fire ? cfg[3:0] : gap_w != 0 ? gap_w - 4'd1 : 4'd0;
      if (fire && !we) begin rq[r_in] <= sel_b; r_in <= r_in + 1'b1; end
      if (m_rd_valid) r_out <= r_out + 1'b1;
      r_n <= r_n + (fire && !we) - m_rd_valid;
      if (fire && we) begin wq[w_in] <= sel_b; w_in <= w_in + 1'b1; end
      if (wd_fire) w_out <= w_out + 1'b1;
      w_n <= w_n + (fire && we) - wd_fire;
    end
endmodule
`default_nettype wire
