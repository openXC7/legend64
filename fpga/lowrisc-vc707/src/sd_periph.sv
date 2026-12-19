// See LICENSE for license details (Solderpad Hardware License 0.51, as periph_soc.sv, from which this is taken).
//
// sd_periph: the SD-card section of periph_soc.sv (src/main/verilog) on its own, for the legend64 system on the
// VC707. The controller is lowRISC's sd_top (sd_cmd_serial_host, sd_data_serial_host, the CRCs: the
// data engine and sd_top itself in this board's copies, see README);
// what is here is what periph_soc.sv has round it: the registers the processor writes and reads, the 4 KiB
// dual-port buffer in which a block waits to be read or has been written, and the SD clock.
//
// The processor's side is legend64's register port in its memory form (legend64_soc dcsr_*): a doubleword at
// `addr` with byte enables, `req` held until `ack`, `ack` until `req` has gone.
//   addr[11:5] = 0: the registers, one in each doubleword (index addr[4:0]), as periph_soc.sv has them at
//                 hid_addr[7:3], so lowRISC's drivers' register numbers stand:
//     written:  0 align   1 clock divider (8 bits: SD clock = clk / (2 * (n + 1)))   2 argument   3 command index
//               4 {data_start[2:0], setting[2:0]}   5 start   6 {sd_reset, clock on, data runs, command runs}
//               7 block count   8 block size   9 timeout (SD clocks)   10 DMA: the address of the data in main
//               memory (a multiple of 8), bit 0 set to use it   11 interrupt enable   15 LEDs
//     read:     0-3 response words   4 command wait count   5 status   6,7 the command packet   8 data wait count
//               9 transfer count   10 DMA: blocks begun (to the card) or in memory (from it)   12 card detect (1: no card)   13 buffer transfer address   14 interrupt status
//               {no card, card, data finished, command finished}   16-27 what was written to 0-11
//   addr[11:5] = 1: the SD Host Controller standard's register set (sdhci_regs.sv), a byte of it at each byte
//                 of doublewords 32 to 63 (so at byte offset 0x100 of this module's range). A write to it gives
//                 it the host; a write to register 6 above gives the host back to the registers above.
//   addr[11] = 1: the buffer, 512 doublewords (addr[8:0]).
// DMA (register 10, bit 0): the data goes between the card and main memory through the SoC's device port into
// the cache (legend64_soc x_*: the port the Ethernet MAC uses), so what the card's data and the processor see
// is one memory, and a transfer is not held to the buffer's eight blocks. The address is a multiple of 8 and
// the block size 512. Whole blocks pass through the buffer, used as a ring: a block is begun on the card's
// lines only when it can be finished without the memory, and the SD clock is never stopped (see "DMA" below). With bit 0 clear the data is in
// the buffer, as in periph_soc.sv.
// What differs from periph_soc.sv, and why:
//   * the SD clock is the system clock divided (as lowRISC's sd_clock_divider, which its earlier systems
//     had) and not a clock generator reprogrammed through register 1 and register 10:
//     register 1 is the divider, and the driver needs no table of generator settings for the board's clock.
//   * the card's lines are taken through two flip-flops on the system clock (the SD clock is derived from it)
//     and then kept at each rising edge of the SD clock, where periph_soc.sv has a majority filter on a
//     200 MHz clock: the controller, which takes them at the falling edge, then sees each bit the card sent
//     exactly one SD clock late, whatever the delay through the level shifter is. Taken straight from the
//     flip-flops they arrived about when the controller looked: a bit was sometimes seen twice or not at all
//     (on the board: CRC errors, and blocks of a multiple-block read begun early).
//   * the data lines are driven high while command 0 is sent: the VC707's slot is behind an auto-direction
//     level shifter (TXB0108) which holds whatever level its lines last had, and a card that sees DAT3 low at
//     command 0 goes to SPI mode and answers no command after it.
//   * the pads' buffers are in the top level (sd_*_o / _oe / _i here).
`default_nettype none
module sd_periph #(
    // the SD side's clock (clk_sd) over the system clock, as SD_NUM / SD_DEN; the divider for the fastest SD clock
    // and that clock in MHz (for the standard's capabilities); the cycles of clk_sd after the SD clock's rising
    // edge at which the card's lines are kept (register 12)
    parameter integer   SD_NUM   = 1,
    parameter integer   SD_DEN   = 1,
    parameter [7:0]     FAST_N   = 8'd3,
    parameter [7:0]     BASE_MHZ = 8'd9,
    parameter [1:0]     CAP_DLY  = 2'd0
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         clk_sd,      // the SD side's clock: any relation to clk, or none
    // the register port
    input  wire         req,
    input  wire         we,
    input  wire  [11:0] addr,        // doubleword index
    input  wire  [7:0]  be,
    input  wire  [63:0] wdata,
    output reg          ack,
    output reg   [63:0] rdata,
    output reg          irq,
    output reg   [21:0] to_led,
    // the SoC's DMA port (legend64_soc x_*): a doubleword of main memory with byte enables
    output wire         x_req,
    output wire         x_we,
    output wire  [29:0] x_addr,
    output wire  [63:0] x_wdata,
    output wire  [7:0]  x_be,
    input  wire         x_gnt,
    input  wire         x_rvalid,
    input  wire  [63:0] x_rdata,
    // the card
    output wire         sd_clk_o,    // the clock pad's value
    output wire         sd_clk_oe,
    output wire         sd_cmd_o,
    output wire         sd_cmd_oe,
    input  wire         sd_cmd_i,
    output wire  [3:0]  sd_dat_o,
    output wire         sd_dat_oe,
    input  wire  [3:0]  sd_dat_i,
    input  wire         sd_detect    // 1: no card
);
   wire        rstn = !rst;
   // ---- the bus: one access in two cycles
   reg         busy;
   wire        go     = req && !ack && !busy;
   wire        wr_reg = go && we && |be && addr[11:5] == 7'd0;
   // the standard host controller's registers (sdhci_regs.sv) at doublewords 32 to 63: byte offset 0x100
   wire        wr_std = go && we && addr[11:5] == 7'd1;
   reg         std;                         // they are in use: they stand in for this module's own below
   wire [63:0] h_rdata;
   wire        h_irq, h_start;
   wire [9:0]  h_div;
   wire [31:0] h_arg, h_timeout, h_dma;
   wire [5:0]  h_cmd;
   wire [2:0]  h_setting, h_data_start;
   wire [3:0]  h_rst;
   wire [15:0] h_blkcnt;
   wire [11:0] h_blksize;
   wire        buf_en = go && addr[11];
   wire [7:0]  buf_we = (buf_en && we) ? be : 8'h00;

   // ---- registers, system clock
   reg [1:0]   l_align;
   reg [7:0]   l_div;
   reg         l_div_raw;                   // register 1, bit 8: the divider is of clk_sd as it stands
   reg [9:0]   l_divf;                      // the divider of clk_sd that gives the SD clock register 1 asks for
   reg [1:0]   l_cap;                       // register 12: when the card's lines are kept
   // (n + 1) * SD_NUM / SD_DEN, rounded up, less one: by the ratio as a 16-bit binary fraction
   localparam [31:0] DIV_K = (SD_NUM * 65536 + SD_DEN - 1) / SD_DEN;
   wire [31:0] l_div_x = ({24'd0, l_div} + 32'd1) * DIV_K + 32'h0000_ffff;
   reg [31:0]  l_cmd_arg, l_cmd_timeout;
   reg [5:0]   l_cmd_i;
   reg [2:0]   l_data_start, l_cmd_setting;
   reg         l_cmd_start;
   reg         l_reset, l_clk_rst, l_data_rst, l_cmd_rst;
   reg [15:0]  l_blkcnt;
   reg [11:0]  l_blksize;
   reg [3:0]   sd_irq_en_reg, sd_irq_stat_reg;
   reg [31:0]  l_dma;                       // the data's address in main memory; bit 0: DMA
   // what the host runs on: these registers, or the standard set's sequencer
   wire [1:0]  sd_align_reg       = std ? 2'd0 : l_align;
   wire [9:0]  sd_div_reg         = std ? h_div : l_divf;
   wire [31:0] sd_cmd_arg_reg     = std ? h_arg : l_cmd_arg;
   wire [31:0] sd_cmd_timeout_reg = std ? h_timeout : l_cmd_timeout;
   wire [5:0]  sd_cmd_i_reg       = std ? h_cmd : l_cmd_i;
   wire [2:0]  sd_data_start_reg  = std ? h_data_start : l_data_start;
   wire [2:0]  sd_cmd_setting_reg = std ? h_setting : l_cmd_setting;
   wire        sd_cmd_start_reg   = std ? h_start : l_cmd_start;
   wire        sd_reset, sd_clk_rst, sd_data_rst, sd_cmd_rst;
   assign {sd_reset, sd_clk_rst, sd_data_rst, sd_cmd_rst} = std ? h_rst : {l_reset, l_clk_rst, l_data_rst, l_cmd_rst};
   wire [15:0] sd_blkcnt_reg      = std ? h_blkcnt : l_blkcnt;
   wire [11:0] sd_blksize_reg     = std ? h_blksize : l_blksize;
   wire [31:0] sd_dma_reg         = std ? h_dma : l_dma;
   reg         sd_detect_reg;
   wire [31:0] sd_status;                   // (on clk_sd)
   wire [31:0] sd_status_s;                 // the same on the system clock: "back to the system clock", below
   wire        drained;                     // (DMA, below) what was read from the card is all in memory

   always @(posedge clk)
     if (rst)
       begin
          l_align <= 0; l_div <= 8'd255; l_div_raw <= 1'b0; l_divf <= 10'h3ff; l_cap <= CAP_DLY; l_cmd_arg <= 0; l_cmd_i <= 0;
          l_data_start <= 0; l_cmd_setting <= 0; l_cmd_start <= 0;
          l_reset <= 0; l_clk_rst <= 0; l_data_rst <= 0; l_cmd_rst <= 0;
          l_blkcnt <= 0; l_blksize <= 0; l_cmd_timeout <= 0;
          sd_irq_stat_reg <= 0; sd_irq_en_reg <= 0; irq <= 0; to_led <= 0; l_dma <= 0; std <= 1'b0;
       end
     else
       begin
          sd_irq_stat_reg <= {~sd_detect_reg, sd_detect_reg, sd_status_s[10] && drained, sd_status_s[8]};
          irq <= std ? h_irq : |(sd_irq_en_reg & sd_irq_stat_reg);
          l_divf <= l_div_raw ? {2'b00, l_div} : (|l_div_x[31:26]) ? 10'h3ff : l_div_x[25:16] - 10'd1;
          // whichever set of registers was written last has the host: the standard one from any write to
          // it, this one from a write to its reset register (as every driver here begins)
          if (wr_std && |be) std <= 1'b1;
          if (wr_reg && addr[3:0] == 4'd6) std <= 1'b0;
          if (wr_reg)
            case (addr[3:0])
              0: l_align <= wdata[1:0];
              1: {l_div_raw, l_div} <= wdata[8:0];
              2: l_cmd_arg <= wdata[31:0];
              3: l_cmd_i <= wdata[5:0];
              4: {l_data_start, l_cmd_setting} <= wdata[5:0];
              5: l_cmd_start <= wdata[0];
              6: {l_reset, l_clk_rst, l_data_rst, l_cmd_rst} <= wdata[3:0];
              7: l_blkcnt <= wdata[15:0];
              8: l_blksize <= wdata[11:0];
              9: l_cmd_timeout <= wdata[31:0];
              10: l_dma <= {wdata[31:3], 2'b00, wdata[0]};
              11: sd_irq_en_reg <= wdata[3:0];
              12: l_cap <= wdata[1:0];
              15: to_led <= wdata[21:0];
              default:;
            endcase
       end

   // ---- from here to the buffer, everything is on clk_sd (the SD side). What the registers above say comes
   // across through sd_cfg_sync (below): a value is taken when it has been the same for two cycles of clk_sd,
   // so each register arrives whole, a few cycles late. The software, and the standard set's sequencer, write
   // a command's registers first and start it afterwards, as they always have.
   wire        blk_go;                      // (DMA, below) the next block may be begun
   wire        sd_hold;                     // (DMA, below) the clock waits for the memory: the standard's registers only
   wire [3:0]  q_rst;                       // {sd_reset, clock on, data runs, command runs}
   wire        q_start, q_dma, q_blk_go, q_hold;
   wire [5:0]  q_ds;
   wire [7:0]  q_cmd;
   wire [31:0] q_arg, q_timeout;
   wire [15:0] q_blkcnt;
   wire [11:0] q_blksize;
   wire [9:0]  q_div;
   wire [1:0]  q_cap;
   sd_cfg_sync #(.W(4))  x_rst  (.clk(clk_sd), .d({sd_reset, sd_clk_rst, sd_data_rst, sd_cmd_rst}), .q(q_rst));
   sd_cfg_sync #(.W(1))  x_st   (.clk(clk_sd), .d(sd_cmd_start_reg), .q(q_start));
   sd_cfg_sync #(.W(6))  x_ds   (.clk(clk_sd), .d({sd_data_start_reg, sd_cmd_setting_reg}), .q(q_ds));
   sd_cfg_sync #(.W(8))  x_cmd  (.clk(clk_sd), .d({sd_align_reg, sd_cmd_i_reg}), .q(q_cmd));
   sd_cfg_sync #(.W(32)) x_arg  (.clk(clk_sd), .d(sd_cmd_arg_reg), .q(q_arg));
   sd_cfg_sync #(.W(32)) x_tmo  (.clk(clk_sd), .d(sd_cmd_timeout_reg), .q(q_timeout));
   sd_cfg_sync #(.W(16)) x_cnt  (.clk(clk_sd), .d(sd_blkcnt_reg), .q(q_blkcnt));
   sd_cfg_sync #(.W(13)) x_siz  (.clk(clk_sd), .d({sd_dma_reg[0], sd_blksize_reg}), .q({q_dma, q_blksize}));
   sd_cfg_sync #(.W(12)) x_div  (.clk(clk_sd), .d({l_cap, sd_div_reg}), .q({q_cap, q_div}));
   sd_cfg_sync #(.W(2))  x_go   (.clk(clk_sd), .d({sd_hold, blk_go}), .q({q_hold, q_blk_go}));
   wire        s_clk_on = q_rst[2], s_data_run = q_rst[1], s_cmd_run = q_rst[0];

   // ---- the SD clock: clk_sd divided, running only while it is switched on (register 6, bit 2)
   wire        sd_rise, sd_fall, sd_pad;
   sd_periph_clk sd_clk_div (.CLK(clk_sd), .DIVIDER(q_div), .RST(!s_clk_on), .HOLD(q_hold), .SD_PAD(sd_pad), .RISE(sd_rise), .FALL(sd_fall));

   // ---- the registers in the SD clock's domain (the software writes them, then starts)
   reg [2:0]   sd_data_start, sd_cmd_setting;
   reg [1:0]   sd_align;
   reg [15:0]  sd_blkcnt;
   reg [11:0]  sd_blksize;
   reg [5:0]   sd_cmd_i_s;
   reg [31:0]  sd_cmd_arg, sd_cmd_timeout;
   reg         sd_cmd_start;
   always @(posedge clk_sd) if (sd_rise)
     begin
        {sd_align, sd_cmd_i_s} <= q_cmd;
        sd_cmd_arg <= q_arg;
        {sd_data_start, sd_cmd_setting} <= q_ds;
        sd_cmd_start <= q_start;
        sd_blkcnt <= q_blkcnt;
        sd_blksize <= q_blksize;
        sd_cmd_timeout <= q_timeout;
     end

   // ---- the card's lines in
   (* ASYNC_REG = "TRUE" *) reg [1:0]   cmd_sync;
   (* ASYNC_REG = "TRUE" *) reg [3:0]   dat_sync0, dat_sync1;
   reg         cmd_cap, cmd_sync2, cmd_sync3;
   reg [3:0]   dat_sync2, dat_sync3;
   // each line as the majority of its last three samples: a spike of one sample is not seen
   wire        cmd_maj = (cmd_sync[1] & cmd_sync2) | (cmd_sync[1] & cmd_sync3) | (cmd_sync2 & cmd_sync3);
   wire [3:0]  dat_maj = (dat_sync1 & dat_sync2) | (dat_sync1 & dat_sync3) | (dat_sync2 & dat_sync3);
   reg [3:0]   dat_cap;
   // The card puts a bit out when its clock falls, which is where the host's rises. It is kept q_cap cycles of
   // clk_sd after the host's next rising edge (0 to 3: before the falling edge, where the controller takes it
   // in): with a fast clock the bit's way out through the level shifter and back takes a good part of an SD
   // clock, and the samples the majority is of should lie where the bit stands, not where it arrives.
   reg [2:0]   rise_d;
   wire        cap_now = q_cap == 2'd0 ? sd_rise : rise_d[q_cap - 2'd1];
   always @(posedge clk_sd)
     begin
        cmd_sync  <= {cmd_sync[0], sd_cmd_i};
        dat_sync0 <= sd_dat_i;
        dat_sync1 <= dat_sync0;
        cmd_sync2 <= cmd_sync[1]; cmd_sync3 <= cmd_sync2; dat_sync2 <= dat_sync1; dat_sync3 <= dat_sync2;
        rise_d <= {rise_d[1:0], sd_rise};
        if (cap_now) begin cmd_cap <= cmd_maj; dat_cap <= dat_maj; end
     end

   // ---- the controller
   wire        tx_rd, rx_wr_en, cmd_oe, dat_oe, cmd_to_mem;
   wire [3:0]  dat_to_mem;
   wire [31:0] data_in_rx, data_out_tx;
   wire [9:0]  sd_xfr_addr;
   wire [133:0] sd_cmd_response;
   wire [31:0] sd_cmd_wait, sd_data_wait;
   wire [47:0] sd_cmd_packet;
   wire [6:0]  sd_cmd_crc_val;
   wire [15:0] sd_transf_cnt;
   wire        sd_cmd_finish, sd_data_finish, sd_cmd_crc_ok, sd_cmd_index_ok;
   assign sd_status[3:0] = 4'b0;

   sd_top sdtop(
       .sd_clk     (clk_sd),
       .sd_rise_i  (sd_rise),
       .sd_fall_i  (sd_fall),
       .cmd_rst    (!s_cmd_run),
       .data_rst   (!s_data_run),
       .setting_i  (sd_cmd_setting),
       .timeout_i  (sd_cmd_timeout),
       .cmd_i      (sd_cmd_i_s),
       .arg_i      (sd_cmd_arg),
       .start_i    (sd_cmd_start),
       .sd_data_start_i(sd_data_start),
       .sd_align_i (sd_align),
       .sd_blkcnt_i(sd_blkcnt),
       .sd_blksize_i(sd_blksize),
       .sd_data_i  (data_out_tx),
       .sd_dat_to_host(dat_cap),
       .sd_cmd_to_host(cmd_cap),
       .sd_blk_go_i(q_blk_go),
       .finish_cmd_o(sd_cmd_finish),
       .finish_data_o(sd_data_finish),
       .response0_o(sd_cmd_response[38:7]),
       .response1_o(sd_cmd_response[70:39]),
       .response2_o(sd_cmd_response[102:71]),
       .response3_o(sd_cmd_response[133:103]),
       .crc_ok_o   (sd_cmd_crc_ok),
       .index_ok_o (sd_cmd_index_ok),
       .transf_cnt_o(sd_transf_cnt),
       .wait_o     (sd_cmd_wait),
       .wait_data_o(sd_data_wait),
       .status_o   (sd_status[31:4]),
       .packet0_o  (sd_cmd_packet[31:0]),
       .packet1_o  (sd_cmd_packet[47:32]),
       .crc_val_o  (sd_cmd_crc_val),
       .crc_actual_o(sd_cmd_response[6:0]),
       .sd_rd_o    (tx_rd),
       .sd_we_o    (rx_wr_en),
       .sd_data_o  (data_in_rx),
       .sd_dat_to_mem(dat_to_mem),
       .sd_cmd_to_mem(cmd_to_mem),
       .sd_cmd_oe  (cmd_oe),
       .sd_dat_oe  (dat_oe),
       .sd_xfr_addr(sd_xfr_addr));

   // ---- the pads: the clock driven only while it is on; the data lines high through command 0
   wire        cmd0_hold = cmd_oe && sd_cmd_i_s == 6'd0 && !dat_oe;
   assign sd_clk_o  = sd_pad;
   assign sd_clk_oe = s_clk_on;
   assign sd_cmd_o  = cmd_to_mem;
   assign sd_cmd_oe = cmd_oe;
   assign sd_dat_o  = cmd0_hold ? 4'hf : dat_to_mem;
   assign sd_dat_oe = dat_oe || cmd0_hold;

   // ---- the buffer, 512 doublewords: the SD side (clk_sd) on the falling edge of the SD clock, the other on clk
   // (the processor's, or, in a DMA transfer, the mover's below)
   reg         sd_xfr_addr_prev;
   always @(posedge clk_sd) if (sd_fall && tx_rd) sd_xfr_addr_prev <= sd_xfr_addr[0];
   wire [63:0] douta, doutb;
   wire [31:0] swapbein = {data_in_rx[7:0], data_in_rx[15:8], data_in_rx[23:16], data_in_rx[31:24]};
   wire        dma = sd_dma_reg[0];
   wire [7:0]  rx_wr = rx_wr_en ? (sd_xfr_addr[0] ? 8'hF0 : 8'h0F) : 8'h00;
   assign data_out_tx = sd_xfr_addr_prev ? {douta[39:32], douta[47:40], douta[55:48], douta[63:56]}
                                         : {douta[7:0], douta[15:8], douta[23:16], douta[31:24]};
   reg         mv_en, mv_we;                // the mover's access to the buffer
   reg  [8:0]  mv_addr;
   reg  [63:0] mv_q;
   sd_periph_buf sd_buf (
       .clka(clk_sd), .ena((tx_rd | rx_wr_en) && sd_fall), .wea(rx_wr), .addra(sd_xfr_addr[9:1]), .dina({swapbein, swapbein}), .douta(douta),
       .clkb(clk), .enb(buf_en | mv_en), .web(mv_en ? {8{mv_we}} : buf_we), .addrb(mv_en ? mv_addr : addr[8:0]),
       .dinb(mv_en ? mv_q : wdata), .doutb(doutb));

   // ---- DMA. The controller sends from and receives into the buffer exactly as without DMA; the buffer is
   // then a ring of eight 512-byte blocks (the controller's address counter wraps there), and a mover on the
   // system clock carries whole blocks between it and main memory, a doubleword at each access of the SoC's
   // device port:
   //   to the card:   blocks are fetched ahead into the ring, as far as there is room; the controller begins
   //                  a block only when all of it is there, and until then waits, the lines idle: a card
   //                  waits for the next block of a write as long as it takes.
   //   from the card: each block received is carried to memory. A card does not wait: if, at the end of a
   //                  block, the ring has no room for all of the next, the controller ends the transfer
   //                  there. The blocks done can be read (register 10); the driver stops the card, as
   //                  after any read of several blocks, and asks for the rest again. "Data finished"
   //                  (status and interrupt) waits for the last block received to be in memory.
   // So blk_go, below, is the only thing the memory's pace touches, and only between blocks: a block once
   // begun is sent or received at the SD clock's own pace, and the SD clock is never stopped. (Before, each
   // 32-bit word was an access of the port with the clock held meanwhile, anywhere in a block.)
   // A block of fewer than 512 bytes (what a card says of itself: 8 or 64 bytes, one block) goes the same way,
   // from the head of the buffer: its last 32-bit word and its last doubleword are these.
   wire [11:0] blksz_m1 = sd_blksize_reg - 12'd1;
   wire [5:0]  last_dw  = blksz_m1[8:3];
   // The SD side says "a block has been received" (its last word is in the buffer) and "a block has been
   // begun" (the transfer count has left zero) by turning a flip-flop over; the mover sees each turn two
   // cycles of clk later.
   wire [11:0] s_blksz_m1 = sd_blksize - 12'd1;
   reg         rxb_tgl_sd = 1'b0, txb_tgl_sd = 1'b0, cnt_nz_sd = 1'b0;
   always @(posedge clk_sd)
     begin
        if (sd_fall && rx_wr_en && q_dma && sd_xfr_addr[6:0] == s_blksz_m1[8:2]) rxb_tgl_sd <= ~rxb_tgl_sd;
        cnt_nz_sd <= sd_transf_cnt != 16'd0;
        if (sd_transf_cnt != 16'd0 && !cnt_nz_sd) txb_tgl_sd <= ~txb_tgl_sd;
     end
   (* ASYNC_REG = "TRUE" *) reg [1:0] rxb_x, txb_x;
   always @(posedge clk) begin rxb_x <= {rxb_x[0], rxb_tgl_sd}; txb_x <= {txb_x[0], txb_tgl_sd}; end
   wire        rxb_tgl = rxb_x[1], txb_tgl = txb_x[1];
   localparam  MV_IDLE = 3'd0, MV_FRD = 3'd1, MV_FWAIT = 3'd2, MV_FWR = 3'd3, MV_DRD = 3'd4, MV_DWR = 3'd5;
   reg  [2:0]  mv;
   reg  [15:0] fb, hb, rb, db;              // blocks: fetched, begun by the controller; received, carried to memory
   reg  [5:0]  dw;                          // the doubleword of the block the mover is at
   reg         rxb_seen, txb_seen;
   // (simulation only, +sdslow=N: the mover rests N cycles after each doubleword, as a memory port that is
   // busy elsewhere would make it; with N large the controller has to wait for blocks and end reads short)
   reg  [15:0] mv_slow;
   reg  [15:0] mv_slow_leg = 0, mv_slow_std = 0;      // (+sdslowstd=N: while the standard's registers have the host)
`ifndef SYNTHESIS
   initial begin : slow_arg integer n; if ($value$plusargs("sdslow=%d", n)) mv_slow_leg = n[15:0]; if ($value$plusargs("sdslowstd=%d", n)) mv_slow_std = n[15:0]; end
`endif
   wire [15:0] mv_slow_set = std ? mv_slow_std : mv_slow_leg;
`ifndef SYNTHESIS
   integer     n_hold = 0;                  // cycles the card's clock was held
   always @(posedge clk) if (sd_hold) n_hold <= n_hold + 1;
   final if (n_hold != 0) $display("@@ sd_periph: the card's clock was held for %0d cycles", n_hold);
`endif
   wire        dma_wr   = sd_data_start_reg[0];                    // memory to card
   wire        dma_rd   = sd_data_start_reg[1];
   wire        dma_run  = dma && sd_data_rst && sd_clk_rst;
   wire [15:0] ahead    = fb - hb;          // fetched and not begun
   wire [15:0] behind   = rb - db;          // received and not yet in memory
   wire        fill_go  = dma_run && dma_wr && fb != sd_blkcnt_reg && ahead < 16'd7;
   wire        drain_go = dma_run && dma_rd && db != rb;
   assign      drained  = !(dma_run && dma_rd) || (db == rb && rxb_tgl == rxb_seen);
   assign blk_go  = !dma_run || (dma_wr ? fb != hb : behind < 16'd7);
   wire [15:0] mv_blk   = (mv == MV_DRD || mv == MV_DWR) ? db : fb;
   wire [26:0] mv_dwadr = sd_dma_reg[29:3] + {5'b0, mv_blk, dw};
   assign x_req   = mv == MV_FRD || mv == MV_DWR;
   assign x_we    = mv == MV_DWR;
   assign x_addr  = {mv_dwadr, 3'b000};
   assign x_wdata = doutb;
   assign x_be    = (dw == last_dw && !blksz_m1[2]) ? 8'h0F : 8'hFF;      // (a block that ends with half a doubleword)
   // The standard's registers have no way to say that a read ended short, and a standard host holds the
   // card's clock when it has no room: so does this one then, as soon as only the block now arriving has
   // room in the ring, until the mover has made more. The engines see no SD clock meanwhile and nothing
   // else; the card waits. (With the board's own registers the clock is never held, as before.)
   assign sd_hold = std && dma_run && dma_rd && behind >= 16'd7;
   always @(posedge clk)
     if (rst || !dma_run)
       begin
          mv <= MV_IDLE; fb <= 0; hb <= 0; rb <= 0; db <= 0; dw <= 0; rxb_seen <= rxb_tgl; txb_seen <= txb_tgl;
          mv_en <= 1'b0; mv_we <= 1'b0; mv_slow <= 0;
       end
     else
       begin
          mv_en <= 1'b0; mv_we <= 1'b0;
          if (txb_tgl != txb_seen) begin txb_seen <= txb_tgl; if (dma_wr) hb <= hb + 16'd1; end
          if (rxb_tgl != rxb_seen) begin rxb_seen <= rxb_tgl; rb <= rb + 16'd1; end
          case (mv)
            MV_IDLE:
              if (mv_slow != 0) mv_slow <= mv_slow - 1;
              else if (fill_go) mv <= MV_FRD;
              else if (drain_go) begin mv_en <= 1'b1; mv_addr <= {db[2:0], dw}; mv <= MV_DRD; end
            MV_FRD:   if (x_gnt) mv <= MV_FWAIT;
            MV_FWAIT: if (x_rvalid) begin mv_q <= x_rdata; mv_en <= 1'b1; mv_we <= 1'b1; mv_addr <= {fb[2:0], dw}; mv <= MV_FWR; end
            MV_FWR:   begin dw <= dw + 6'd1; if (dw == last_dw) begin dw <= 0; fb <= fb + 16'd1; end mv <= MV_IDLE; mv_slow <= mv_slow_set; end
            MV_DRD:   mv <= MV_DWR;         // (the buffer is read at this edge: its output stands from the next cycle)
            MV_DWR:   if (x_gnt) begin dw <= dw + 6'd1; if (dw == last_dw) begin dw <= 0; db <= db + 16'd1; end mv <= MV_IDLE; mv_slow <= mv_slow_set; end
            default:  mv <= MV_IDLE;
          endcase
       end

   // ---- status and responses back to the system clock: each through two flip-flops, and the two "finished"
   // bits through two more, so that when the system clock's side sees a command or its data finished, the
   // answer, the counts and the CRC flags that finished with it are all there
   (* ASYNC_REG = "TRUE" *) reg [133:0] rsp_x;
   (* ASYNC_REG = "TRUE" *) reg [31:0]  st_x, cw_x, dw_x;
   (* ASYNC_REG = "TRUE" *) reg [47:0]  pk_x;
   (* ASYNC_REG = "TRUE" *) reg [15:0]  tc_x;
   (* ASYNC_REG = "TRUE" *) reg [9:0]   xa_x;
   (* ASYNC_REG = "TRUE" *) reg [4:0]   lv_x, lv_s;
   (* ASYNC_REG = "TRUE" *) reg [2:0]   tick_x;
   reg         sd_tgl = 1'b0;               // turns over at each rising edge of the SD clock
   always @(posedge clk_sd) if (sd_rise) sd_tgl <= ~sd_tgl;
   reg [133:0] sd_cmd_response_reg;
   reg [31:0]  sd_status_reg, sd_status_2, sd_cmd_wait_reg, sd_data_wait_reg;
   reg [47:0]  sd_cmd_packet_reg;
   reg [15:0]  sd_transf_cnt_reg;
   reg [9:0]   sd_xfr_addr_reg;
   reg [31:0]  sd_cmd_resp_sel;
   reg [1:0]   fin_c, fin_d;
   assign sd_status_s = {sd_status_2[31:11], fin_d[1], sd_status_2[9], fin_c[1], sd_status_2[7:0]};
   wire        sd_tick = tick_x[2] ^ tick_x[1];        // an SD clock has begun (while it is not faster than clk / 2)
   always @(posedge clk)
     begin
        st_x <= sd_status; sd_status_2 <= st_x;
        fin_c <= {fin_c[0], sd_status_2[8]}; fin_d <= {fin_d[0], sd_status_2[10]};
        sd_status_reg <= {sd_status_s[31:11], sd_status_s[10] && drained, sd_status_s[9:0]};
        rsp_x <= sd_cmd_response; sd_cmd_response_reg <= rsp_x;
        cw_x <= sd_cmd_wait; sd_cmd_wait_reg <= cw_x;
        dw_x <= sd_data_wait; sd_data_wait_reg <= dw_x;
        pk_x <= sd_cmd_packet; sd_cmd_packet_reg <= pk_x;
        tc_x <= sd_transf_cnt; sd_transf_cnt_reg <= tc_x;
        xa_x <= sd_xfr_addr; sd_xfr_addr_reg <= xa_x;
        lv_x <= {cmd_cap, dat_cap}; lv_s <= lv_x;
        tick_x <= {tick_x[1:0], sd_tgl};
        sd_detect_reg <= sd_detect;
     end
   always @(*)
     case (addr[4:0])
       0: sd_cmd_resp_sel = sd_cmd_response_reg[38:7];
       1: sd_cmd_resp_sel = sd_cmd_response_reg[70:39];
       2: sd_cmd_resp_sel = sd_cmd_response_reg[102:71];
       3: sd_cmd_resp_sel = {1'b0, sd_cmd_response_reg[133:103]};
       4: sd_cmd_resp_sel = sd_cmd_wait_reg;
       5: sd_cmd_resp_sel = sd_status_reg;
       6: sd_cmd_resp_sel = sd_cmd_packet_reg[31:0];
       7: sd_cmd_resp_sel = {16'b0, sd_cmd_packet_reg[47:32]};
       8: sd_cmd_resp_sel = sd_data_wait_reg;
      10: sd_cmd_resp_sel = {16'b0, dma_wr ? hb : db};
       9: sd_cmd_resp_sel = {16'b0, sd_transf_cnt_reg};
      12: sd_cmd_resp_sel = {31'b0, sd_detect_reg};
      13: sd_cmd_resp_sel = {22'b0, sd_xfr_addr_reg};
      14: sd_cmd_resp_sel = {28'b0, sd_irq_stat_reg};
      16: sd_cmd_resp_sel = {30'b0, sd_align_reg};
      17: sd_cmd_resp_sel = {22'b0, sd_div_reg};
      18: sd_cmd_resp_sel = sd_cmd_arg_reg;
      19: sd_cmd_resp_sel = {26'b0, sd_cmd_i_reg};
      20: sd_cmd_resp_sel = {26'b0, sd_data_start_reg, sd_cmd_setting_reg};
      21: sd_cmd_resp_sel = {31'b0, sd_cmd_start_reg};
      22: sd_cmd_resp_sel = {28'b0, sd_reset, sd_clk_rst, sd_data_rst, sd_cmd_rst};
      23: sd_cmd_resp_sel = {16'b0, sd_blkcnt_reg};
      24: sd_cmd_resp_sel = {20'b0, sd_blksize_reg};
      25: sd_cmd_resp_sel = sd_cmd_timeout_reg;
      26: sd_cmd_resp_sel = sd_dma_reg;
      27: sd_cmd_resp_sel = {28'b0, sd_irq_en_reg};
      28: sd_cmd_resp_sel = {30'b0, l_cap};
      default: sd_cmd_resp_sel = 32'HDEADBEEF;
     endcase

   // ---- the standard host controller's register set
   sdhci_regs #(.FAST_N(FAST_N), .BASE_MHZ(BASE_MHZ)) u_std (
       .clk, .rst, .wr(wr_std), .dw(addr[4:0]), .be, .wdata, .rdata(h_rdata), .irq(h_irq),
       .o_div(h_div), .o_arg(h_arg), .o_cmd(h_cmd), .o_setting(h_setting), .o_data_start(h_data_start), .o_start(h_start),
       .o_rst(h_rst), .o_blkcnt(h_blkcnt), .o_blksize(h_blksize), .o_timeout(h_timeout), .o_dma(h_dma),
       .sd_rise(sd_tick), .status(sd_status_reg),
       .resp({1'b0, sd_cmd_response_reg[133:103], sd_cmd_response_reg[102:71], sd_cmd_response_reg[70:39], sd_cmd_response_reg[38:7]}),
       .cmd_wait(sd_cmd_wait_reg), .data_wait(sd_data_wait_reg), .blocks_done(dma_wr ? hb : db),
       .dat_level(lv_s[3:0]), .cmd_level(lv_s[4]));

   always @(posedge clk)
     if (rst) begin busy <= 1'b0; ack <= 1'b0; end
     else
       begin
          busy <= go;
          if (busy) begin ack <= 1'b1; rdata <= addr[11] ? doutb : addr[5] ? h_rdata : {32'b0, sd_cmd_resp_sel}; end
          if (!req) ack <= 1'b0;
       end
endmodule

// The SD clock: CLK / (2 * (DIVIDER + 1)), as lowRISC's sd_clock_divider -- but it is not a clock inside the
// FPGA. A divided clock is a flip-flop's output taken across the fabric to a clock buffer, and that route puts
// its tree an unknown way behind the system clock's. Here the host's logic is all on CLK and is told when the
// SD clock rises and falls (RISE, FALL: it does so at the end of this cycle); the only thing that toggles at
// the SD clock's rate is the flip-flop that drives the pad (inverted, as the pad was: the card's clock falls
// where the host's rises). Once out of reset it runs without a break unless HOLD stops it, whole cycles of
// CLK at a time, so that neither half of an SD clock is ever shorter than it should be.
module sd_periph_clk (
    input  wire       CLK,
    input  wire [9:0] DIVIDER,
    input  wire       RST,
    input  wire       HOLD,       // the clock waits where it is: no RISE, no FALL, the pad as it stands
    output reg        SD_PAD,
    output wire       RISE,
    output wire       FALL
);
   reg [9:0] ClockDiv;
   reg       SD_CLK_O;           // the host's SD clock phase
   assign RISE = !RST && !HOLD && ClockDiv == DIVIDER && !SD_CLK_O;
   assign FALL = !RST && !HOLD && ClockDiv == DIVIDER && SD_CLK_O;
   always @(posedge CLK or posedge RST)
     if (RST) begin ClockDiv <= 10'd0; SD_CLK_O <= 0; SD_PAD <= 1; end
     else if (HOLD) ;
     else if (ClockDiv == DIVIDER) begin ClockDiv <= 0; SD_CLK_O <= ~SD_CLK_O; SD_PAD <= SD_CLK_O; end
     else ClockDiv <= ClockDiv + 10'h1;
endmodule

// A register on its way to the SD side's clock: taken when it has been the same for two cycles there, so that it
// arrives whole however its bits' paths differ (they leave on one edge of the other clock).
module sd_cfg_sync #(parameter integer W = 1) (
    input  wire         clk,
    input  wire [W-1:0] d,
    output reg  [W-1:0] q = {W{1'b0}}
);
   (* ASYNC_REG = "TRUE" *) reg [W-1:0] r1 = {W{1'b0}}, r2 = {W{1'b0}};
   reg [W-1:0] r3 = {W{1'b0}};
   always @(posedge clk)
     begin
        r1 <= d; r2 <= r1; r3 <= r2;
        if (r2 == r3) q <= r3;
     end
endmodule

// The buffer: a true dual-port memory of 512 doublewords with byte write enables. Both ports read the old contents on a write, with the output registered once.
module sd_periph_buf (
    input  wire        clka,
    input  wire        ena,
    input  wire [7:0]  wea,
    input  wire [8:0]  addra,
    input  wire [63:0] dina,
    output wire [63:0] douta,
    input  wire        clkb,
    input  wire        enb,
    input  wire [7:0]  web,
    input  wire [8:0]  addrb,
    input  wire [63:0] dinb,
    output wire [63:0] doutb
);
`ifdef SYNTHESIS
   // two block RAMs at 36 bits (32 used), the low and the high word of each doubleword
   genvar half;
   generate for (half = 0; half < 2; half = half + 1) begin : bufmem
      wire [3:0] dpa, dpb;
      RAMB36E1 #(
          .RAM_MODE("TDP"),
          .READ_WIDTH_A(36), .READ_WIDTH_B(36), .WRITE_WIDTH_A(36), .WRITE_WIDTH_B(36),
          .WRITE_MODE_A("READ_FIRST"), .WRITE_MODE_B("READ_FIRST"),
          .DOA_REG(0), .DOB_REG(0),
          .SIM_DEVICE("7SERIES")
      ) ram (
          .CLKARDCLK(clka), .CLKBWRCLK(clkb),
          .ENARDEN(ena), .ENBWREN(enb),
          .REGCEAREGCE(1'b0), .REGCEB(1'b0),
          .RSTRAMARSTRAM(1'b0), .RSTRAMB(1'b0), .RSTREGARSTREG(1'b0), .RSTREGB(1'b0),
          .ADDRARDADDR({1'b0, 1'b0, addra, 5'b00000}),
          .ADDRBWRADDR({1'b0, 1'b0, addrb, 5'b00000}),
          .WEA(wea[4*half +: 4]), .WEBWE({4'b0000, web[4*half +: 4]}),
          .DIADI(dina[32*half +: 32]), .DIPADIP(4'b0000),
          .DIBDI(dinb[32*half +: 32]), .DIPBDIP(4'b0000),
          .DOADO(douta[32*half +: 32]), .DOPADOP(dpa),
          .DOBDO(doutb[32*half +: 32]), .DOPBDOP(dpb),
          .CASCADEINA(1'b0), .CASCADEINB(1'b0), .CASCADEOUTA(), .CASCADEOUTB(),
          .INJECTSBITERR(1'b0), .INJECTDBITERR(1'b0),
          .DBITERR(), .SBITERR(), .ECCPARITY(), .RDADDRECC());
   end endgenerate
`else
   reg [63:0] mem [0:511];
   reg [63:0] qa, qb;
   integer    i;
   always @(posedge clka) if (ena) begin
      qa <= mem[addra];
      for (i = 0; i < 8; i = i + 1) if (wea[i]) mem[addra][8*i +: 8] <= dina[8*i +: 8];
   end
   always @(posedge clkb) if (enb) begin
      qb <= mem[addrb];
      for (i = 0; i < 8; i = i + 1) if (web[i]) mem[addrb][8*i +: 8] <= dinb[8*i +: 8];
   end
   assign douta = qa;
   assign doutb = qb;
`endif
endmodule
`default_nettype wire
