// See LICENSE for license details.
// A memory controller's native port for simulation, as LiteDRAM's is used here: a command is a read or a write
// of one line of 512 bits; reads are answered in the order of their commands, RL clocks or more after them;
// the data of a write is asked for (wd_ready) WL clocks or more after its command, in the order of the write
// commands, with a byte enable for each byte; and everything is done in the order of the commands, so a read
// after a write of the same line sees it. The command port is not ready for about a cycle in every STALL
// (0: always ready).
// The memory itself is only the lines a test uses: the last 16 MiB (the frame buffer: `top`, 131072 lines the last 8, and as many the second buffer's, which is below it in the memory) and
// the first LOW lines (`low`). Other lines are not kept: writing or reading one is counted as an error.
`timescale 1ns / 1ps
module ddr_native_model #(
    parameter int unsigned RL    = 14,
    parameter int unsigned WL    = 4,
    parameter int unsigned STALL = 7,
    parameter int unsigned LOW   = 4096
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         cmd_valid, cmd_we,
    input  wire [23:0]  cmd_addr,
    output wire         cmd_ready,
    input  wire         wd_valid,
    input  wire [511:0] wd_data,
    input  wire [63:0]  wd_we,
    output wire         wd_ready,
    output reg          rd_valid,
    output reg  [511:0] rd_data
);
  reg [511:0] top [0:262143];
  reg [511:0] low [0:LOW-1];
  typedef struct packed { logic we; logic [23:0] addr; logic [31:0] t; } cmd_t;
  cmd_t q [$];
  int unsigned now = 0, errors = 0, n_rd = 0, n_wr = 0, most = 0;
  reg [15:0] lfsr = 16'hace1;
  assign cmd_ready = !rst && q.size() < 24 && (STALL == 0 || lfsr[3:0] % STALL != 0);
  wire head_w = q.size() != 0 && q[0].we && now >= q[0].t;
  assign wd_ready = head_w;
  function automatic bit known(input [23:0] a); return a[23:18] == 6'h3f || a < LOW; endfunction
  always @(posedge clk) begin
    now <= now + 1;
    lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
    rd_valid <= 1'b0;
    if (rst) q.delete();
    else begin
      if (q.size() != 0 && now >= q[0].t) begin
        if (!q[0].we) begin
          rd_valid <= 1'b1;
          rd_data  <= q[0].addr[23:18] == 6'h3f ? top[{!q[0].addr[17], q[0].addr[16:0]}] : low[q[0].addr % LOW];
          if (!known(q[0].addr)) errors++;
          n_rd++;
          void'(q.pop_front());
        end else if (wd_valid) begin
          for (int k = 0; k < 64; k++) if (wd_we[k]) begin
            if (q[0].addr[23:18] == 6'h3f) top[{!q[0].addr[17], q[0].addr[16:0]}][8 * k +: 8] <= wd_data[8 * k +: 8];
            else low[q[0].addr % LOW][8 * k +: 8] <= wd_data[8 * k +: 8];
          end
          if (!known(q[0].addr)) errors++;
          n_wr++;
          void'(q.pop_front());
        end
      end
      if (cmd_valid && cmd_ready) begin
        q.push_back('{we: cmd_we, addr: cmd_addr, t: now + (cmd_we ? WL : RL)});
        if (q.size() > most) most = q.size();
      end
    end
  end
endmodule
