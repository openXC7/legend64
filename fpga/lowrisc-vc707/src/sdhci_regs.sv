// See LICENSE for license details.
//
// sdhci_regs: the SD Host Controller Standard Specification's register set (version 3.00) in front of the SD
// host of sd_periph.sv, so that a standard driver (Linux's sdhci) can use the card slot. It holds the
// standard's registers and does, for each command the driver writes, what this board's own drivers do with
// sd_periph's registers (sw/lowrisc_sd.h, sd_cmd()): the outputs here take the place of those registers while
// the standard's are in use, and the engines behind them (sd_top) are untouched.
//
// The registers are the standard's, at their offsets, a byte at a time through the byte enables of the
// doubleword port (so 8-, 16- and 32-bit accesses are all as the standard has them):
//   00 SDMA address          04 block size    06 block count      08 argument
//   0c transfer mode         0e command (writing its upper byte sends the command)
//   10-1f response           24 present state 28 host control     29 power control
//   2c clock control         2e timeout       2f software reset
//   30 interrupt status      34 status enable 38 signal enable    (normal in the low half, error in the high)
//   40 capabilities          fc slot interrupt status             fe version
//
// What the standard leaves to the host, and what this one has (it says so in its capabilities):
//   * the clock: the base clock is the fastest this host's way of taking the card's lines allows, the system
//     clock / (2 * (FAST_N + 1)), given as BASE_MHZ; the standard's divider N (10 bits) divides it by 2N.
//   * data by SDMA (one address in main memory; sd_periph's mover does it) -- no ADMA2. A boundary of the
//     SDMA buffer is not stopped at (Linux's driver never lays a transfer across one).
//   * 3.3 V only, no high-speed or UHS modes, four data lines or one, blocks of up to 512 bytes.
//   * the slot's detect switch does not work on this board: a card is always reported as present.
//   * a read never ends short: sd_periph holds the card's clock while its buffer has no room (were it not to,
//     the transfer would end with an end-bit error).
// Not here: the buffer data port (register 20: data without DMA) and Auto CMD12 and CMD23. Linux's driver
// uses none of them with a host that has SDMA and no ADMA2 (it sends CMD23 and CMD12 itself, and takes every
// transfer through one buffer of its own for SDMA, the 8 and 64 byte ones too).
`default_nettype none
module sdhci_regs #(
    parameter [7:0] FAST_N   = 8'd3,     // sd_periph's divider for the fastest SD clock
    parameter [7:0] BASE_MHZ = 8'd9      // that clock in MHz, rounded down, for the capabilities
) (
    input  wire         clk,
    input  wire         rst,
    // the register port: a write of the bytes `be` of doubleword `dw`; `rdata` is the doubleword `dw` (combinational)
    input  wire         wr,
    input  wire  [4:0]  dw,
    input  wire  [7:0]  be,
    input  wire  [63:0] wdata,
    output reg   [63:0] rdata,
    output wire         irq,
    // in place of sd_periph's registers
    output wire  [9:0]  o_div,
    output reg   [31:0] o_arg,
    output reg   [5:0]  o_cmd,
    output reg   [2:0]  o_setting,       // 0: a response, 1: a long one, 2: with data
    output reg   [2:0]  o_data_start,    // 0: to the card, 1: from it, 2: four lines
    output reg          o_start,
    output wire  [3:0]  o_rst,           // {0, clock on, data engine runs, command engine runs}
    output reg   [15:0] o_blkcnt,
    output reg   [11:0] o_blksize,
    output wire  [31:0] o_timeout,
    output reg   [31:0] o_dma,
    // what the host says
    input  wire         sd_rise,         // an SD clock has begun (the host's side may be on another clock: the counts
                                         // of SD clocks below allow a few for what it takes to get there and back)
    input  wire  [31:0] status,          // sd_periph's register 5: 5 data CRC ok, 6 CRC ok, 8 command ended, 10 data ended
    input  wire  [127:0] resp,           // its response words 3..0
    input  wire  [31:0] cmd_wait,
    input  wire  [31:0] data_wait,
    input  wire  [15:0] blocks_done,     // DMA: blocks begun (to the card) or in memory (from it)
    input  wire  [3:0]  dat_level,
    input  wire         cmd_level
);
   // ---- a byte of the register set written
   function automatic logic wb(input logic [7:0] off);
      wb = wr && dw == off[7:3] && be[off[2:0]];
   endfunction
   function automatic logic [7:0] wd(input logic [7:0] off);
      wd = wdata[8 * off[2:0] +: 8];
   endfunction

   reg [31:0]  sdma, arg;
   reg [15:0]  blksize, blkcnt, tmode, cmdreg, clkctl, hostctl2;
   reg [7:0]   hostctl, power, blockgap, wakeup;
   reg [3:0]   tmoctl;
   reg [15:0]  st_norm, st_err, en_norm, en_err, sig_norm, sig_err;
   reg [127:0] response;

   localparam [31:0] CAPS = (32'd1 << 24) | (32'd1 << 22) | ({24'd0, BASE_MHZ} << 8) | (32'd1 << 7) | {26'd0, BASE_MHZ[5:0]};

   // ---- the clock: N = 0 the base clock, else base / 2N
   wire [9:0]  divn   = {clkctl[7:6], clkctl[15:8]};
   wire [18:0] divm   = ({11'd0, FAST_N} + 19'd1) * {8'd0, divn, 1'b0};        // (FAST_N + 1) * 2N
   assign o_div       = divn == 10'd0 ? {2'b00, FAST_N} : divm > 19'd1024 ? 10'd1023 : divm[9:0] - 10'd1;
   wire        clk_on = clkctl[0] && clkctl[2];

   // ---- the sequencer: a command as sd_cmd() of sw/lowrisc_sd.h sends it
   localparam [3:0] S_IDLE = 4'd0, S_LOW = 4'd1, S_SET = 4'd2, S_GO = 4'd3, S_CMD = 4'd4, S_DATA = 4'd5,
                    S_BUSY = 4'd6, S_CLEAN = 4'd7, S_CLEAN2 = 4'd8;
   reg [3:0]   st;
   reg [2:0]   ticks;                   // SD clocks in this state (stops at 7)
   reg [24:0]  guard;                   // system clocks in this state: the SD clock may be off
   reg [31:0]  busy_cnt;
   reg         eng_data, eng_cmd;       // the engines out of reset
   reg         has_data, is_read, busy_rsp, crc_chk;
   wire        cmd_go   = wb(8'h0f);    // the command register's upper byte
   wire [31:0] tmo_data = 32'd1 << (5'd13 + {1'b0, tmoctl});
   wire        in_cmd   = st == S_LOW || st == S_SET || st == S_GO || st == S_CMD;
   assign o_timeout     = in_cmd ? 32'd255 : tmo_data;
   assign o_rst         = {1'b0, clk_on, eng_data, eng_cmd};
   wire        cmd_end  = status[8];
   wire        data_end = status[10];
   wire        stuck    = guard[24];
   wire [7:0]  w2e = wd(8'h2e), w2f = wd(8'h2f);        // (a function's result cannot be indexed in every tool)
   wire        swr_all  = wb(8'h2f) && w2f[0];
   wire        swr_cmd  = wb(8'h2f) && w2f[1];
   wire        swr_dat  = wb(8'h2f) && w2f[2];

   // interrupt status bits to set this cycle
   reg [15:0]  set_norm, set_err;
   // the command register as it will be (it is written in the cycle the command starts)
   wire [15:0] cmd_now  = {wd(8'h0f), wb(8'h0e) ? wd(8'h0e) : cmdreg[7:0]};

   always @(posedge clk)
     if (rst || swr_all)
       begin
          st <= S_IDLE; ticks <= 0; guard <= 0; busy_cnt <= 0; eng_data <= 1'b0; eng_cmd <= 1'b0;
          o_arg <= 0; o_cmd <= 0; o_setting <= 0; o_data_start <= 0; o_start <= 1'b0; o_blkcnt <= 0; o_blksize <= 0; o_dma <= 0;
          has_data <= 1'b0; is_read <= 1'b0; busy_rsp <= 1'b0; crc_chk <= 1'b0; response <= 0;
          set_norm <= 0; set_err <= 0;
       end
     else
       begin
          set_norm <= 0; set_err <= 0;
          if (sd_rise && ticks != 3'd7) ticks <= ticks + 3'd1;
          if (!stuck) guard <= guard + 25'd1;
          case (st)
            S_IDLE:
              begin
                 eng_cmd <= 1'b1; eng_data <= 1'b1; o_start <= 1'b0;
                 if (cmd_go)
                   begin
                      has_data <= cmd_now[5]; is_read <= tmode[4]; busy_rsp <= cmd_now[1:0] == 2'b11; crc_chk <= cmd_now[3];
                      o_arg <= arg; o_cmd <= cmd_now[13:8];
                      o_setting <= {cmd_now[5], cmd_now[1:0] == 2'b01, cmd_now[1:0] != 2'b00};
                      o_data_start <= cmd_now[5] ? {hostctl[1], tmode[4], !tmode[4]} : 3'b000;
                      o_blkcnt <= tmode[5] ? blkcnt : 16'd1; o_blksize <= blksize[11:0];
                      o_dma <= (cmd_now[5] && tmode[0]) ? {sdma[31:3], 2'b00, 1'b1} : 32'd0;
                      st <= S_LOW; ticks <= 0; guard <= 0;
                   end
              end
            // the command engine leaves its last command when it has seen "start" low for an SD clock
            S_LOW:   if ((ticks >= 3'd3 && !cmd_end) || stuck) begin eng_data <= 1'b0; st <= S_SET; ticks <= 0; guard <= 0; end
            // the data engine in reset while the command is laid out, then out
            S_SET:   if (ticks >= 3'd3 || stuck) begin eng_data <= 1'b1; st <= S_GO; ticks <= 0; guard <= 0; end
            S_GO:    if (ticks >= 3'd3 || stuck) begin o_start <= 1'b1; st <= S_CMD; ticks <= 0; guard <= 0; end
            S_CMD:
              if (stuck) begin set_err[0] <= 1'b1; st <= S_CLEAN; ticks <= 0; guard <= 0; end          // (no SD clock)
              else if (ticks >= 3'd4 && cmd_end)
                begin
                   response <= resp;
                   guard <= 0; ticks <= 0; busy_cnt <= 0;
                   if (o_setting[0] && cmd_wait >= 32'd255) begin set_err[0] <= 1'b1; st <= S_CLEAN; end   // no answer
                   else if (o_setting[0] && crc_chk && !status[6]) begin set_err[1] <= 1'b1; st <= S_CLEAN; end
                   else
                     begin
                        set_norm[0] <= 1'b1;
                        st <= has_data ? S_DATA : busy_rsp ? S_BUSY : S_CLEAN;
                     end
                end
            S_DATA:
              if (data_end)
                begin
                   // the card's answer to a written block was not "taken"; no data in time; the data's CRC
                   // (the host's "data CRC ok" is the four lines' together after a read)
                   if (data_wait >= 32'hffff_ffe0) set_err[5] <= 1'b1;
                   else if (data_wait >= tmo_data) set_err[4] <= 1'b1;
                   else if (is_read && o_data_start[2] && !status[5]) set_err[5] <= 1'b1;
                   else if (is_read && o_dma[0] && blocks_done != o_blkcnt) set_err[6] <= 1'b1;        // (ended short: to come)
                   else set_norm[1] <= 1'b1;
                   st <= S_CLEAN; ticks <= 0; guard <= 0;
                end
            // an answer with "busy": the card holds DAT0 low until it is ready
            S_BUSY:
              begin
                 if (sd_rise) busy_cnt <= busy_cnt + 32'd1;
                 if (ticks >= 3'd6 && dat_level[0]) begin set_norm[1] <= 1'b1; st <= S_CLEAN; ticks <= 0; guard <= 0; end
                 else if (busy_cnt >= tmo_data) begin set_err[4] <= 1'b1; st <= S_CLEAN; ticks <= 0; guard <= 0; end
              end
            // as sd_idle(): the data engine through reset, "start" low
            S_CLEAN:  begin o_start <= 1'b0; eng_data <= 1'b0; if (ticks >= 3'd3 || stuck) begin st <= S_CLEAN2; ticks <= 0; guard <= 0; end end
            S_CLEAN2: begin eng_data <= 1'b1; if (ticks >= 3'd2 || stuck) st <= S_IDLE; end
            default:  st <= S_IDLE;
          endcase
          if ((swr_cmd || swr_dat) && st != S_IDLE) begin st <= S_CLEAN; ticks <= 0; guard <= 0; end
       end

   // ---- the registers
   integer i;
   always @(posedge clk)
     if (rst || swr_all)
       begin
          sdma <= 0; arg <= 0; blksize <= 0; blkcnt <= 0; tmode <= 0; cmdreg <= 0; clkctl <= 0; hostctl2 <= 0;
          hostctl <= 0; power <= 0; blockgap <= 0; wakeup <= 0; tmoctl <= 0;
          st_norm <= 0; st_err <= 0; en_norm <= 0; en_err <= 0; sig_norm <= 0; sig_err <= 0;
       end
     else
       begin
          for (i = 0; i < 4; i = i + 1)
            begin
               if (wb(8'h00 + i[7:0])) sdma[8 * i +: 8] <= wd(8'h00 + i[7:0]);
               if (wb(8'h08 + i[7:0])) arg[8 * i +: 8]  <= wd(8'h08 + i[7:0]);
            end
          for (i = 0; i < 2; i = i + 1)
            begin
               if (wb(8'h04 + i[7:0])) blksize[8 * i +: 8]  <= wd(8'h04 + i[7:0]);
               if (wb(8'h06 + i[7:0])) blkcnt[8 * i +: 8]   <= wd(8'h06 + i[7:0]);
               if (wb(8'h0c + i[7:0])) tmode[8 * i +: 8]    <= wd(8'h0c + i[7:0]);
               if (wb(8'h0e + i[7:0])) cmdreg[8 * i +: 8]   <= wd(8'h0e + i[7:0]);
               if (wb(8'h2c + i[7:0])) clkctl[8 * i +: 8]   <= wd(8'h2c + i[7:0]);
               if (wb(8'h3e + i[7:0])) hostctl2[8 * i +: 8] <= wd(8'h3e + i[7:0]);
               if (wb(8'h34 + i[7:0])) en_norm[8 * i +: 8]  <= wd(8'h34 + i[7:0]);
               if (wb(8'h36 + i[7:0])) en_err[8 * i +: 8]   <= wd(8'h36 + i[7:0]);
               if (wb(8'h38 + i[7:0])) sig_norm[8 * i +: 8] <= wd(8'h38 + i[7:0]);
               if (wb(8'h3a + i[7:0])) sig_err[8 * i +: 8]  <= wd(8'h3a + i[7:0]);
            end
          if (wb(8'h28)) hostctl  <= wd(8'h28);
          if (wb(8'h29)) power    <= wd(8'h29);
          if (wb(8'h2a)) blockgap <= wd(8'h2a);
          if (wb(8'h2b)) wakeup   <= wd(8'h2b);
          if (wb(8'h2e)) tmoctl   <= w2e[3:0];
          // interrupt status: a 1 written clears; what the sequencer sets (where enabled) wins
          for (i = 0; i < 2; i = i + 1)
            begin
               if (wb(8'h30 + i[7:0])) st_norm[8 * i +: 8] <= st_norm[8 * i +: 8] & ~wd(8'h30 + i[7:0]);
               if (wb(8'h32 + i[7:0])) st_err[8 * i +: 8]  <= st_err[8 * i +: 8] & ~wd(8'h32 + i[7:0]);
            end
          if (|set_norm) st_norm <= (wb(8'h30) ? st_norm & ~{8'h00, wd(8'h30)} : st_norm) | (set_norm & en_norm);
          if (|set_err)  st_err  <= (wb(8'h32) ? st_err & ~{8'h00, wd(8'h32)} : st_err) | (set_err & en_err);
          st_norm[15] <= 1'b0;                          // (bit 15 is the error summary, made on reading)
       end

   wire [15:0] norm_rd = {|st_err, st_norm[14:0]};
   assign irq = |(st_norm[14:0] & sig_norm[14:0]) || |(st_err & sig_err);

   // ---- present state
   wire        cleaning = st == S_CLEAN || st == S_CLEAN2;
   wire        busy_any = st != S_IDLE;
   wire [31:0] present = {7'd0, cmd_level, dat_level, 1'b1 /* write enabled */, 3'b111 /* a card, stable */, 6'd0,
                          busy_any && has_data && is_read, busy_any && has_data && !is_read, 5'd0,
                          busy_any && (has_data || busy_rsp), busy_any && (has_data || busy_rsp), busy_any};

   // ---- reading: the doubleword `dw`
   always @(*)
     case (dw)
       5'h00: rdata = {blkcnt, blksize, sdma};
       5'h01: rdata = {cmdreg, tmode, arg};
       5'h02: rdata = response[63:0];
       5'h03: rdata = response[127:64];
       5'h04: rdata = {present, 32'd0};
       5'h05: rdata = {5'd0, cleaning, cleaning, 1'b0 /* software reset: until the engines are through theirs */, 4'd0, tmoctl, clkctl[15:2], clkctl[0], clkctl[0], wakeup, blockgap, power, hostctl};
       5'h06: rdata = {en_err, en_norm, st_err, norm_rd};
       5'h07: rdata = {hostctl2, 16'd0, sig_err, sig_norm};
       5'h08: rdata = {32'd0, CAPS};
       5'h1f: rdata = {16'h0002, 15'd0, irq, 32'd0};    // version 3.00; slot interrupt status
       default: rdata = 64'd0;
     endcase
endmodule
`default_nettype wire
