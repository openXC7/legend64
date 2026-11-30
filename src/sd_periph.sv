// See LICENSE for license details (Solderpad Hardware License 0.51, as periph_soc.sv, from which this is taken).
//
// sd_periph: the SD-card section of periph_soc.sv (src/main/verilog) on its own, for the legend64 system on the
// VC707. The controller is lowRISC's sd_top (sd_cmd_serial_host, sd_data_serial_host, the CRCs), unmodified;
// what is here is what periph_soc.sv has round it: the registers the processor writes and reads, the 4 KiB
// dual-port buffer in which a block waits to be read or has been written, and the SD clock.
//
// The processor's side is legend64's register port in its memory form (legend64_soc dcsr_*): a doubleword at
// `addr` with byte enables, `req` held until `ack`, `ack` until `req` has gone.
//   addr[11] = 0: the registers, one in each doubleword (index addr[4:0]), as periph_soc.sv has them at
//                 hid_addr[7:3], so lowRISC's drivers' register numbers stand:
//     written:  0 align   1 clock divider (8 bits: SD clock = clk / (2 * (n + 1)))   2 argument   3 command index
//               4 {data_start[2:0], setting[2:0]}   5 start   6 {sd_reset, clock on, data runs, command runs}
//               7 block count   8 block size   9 timeout (SD clocks)   10 DMA: the address of the data in main
//               memory (a multiple of 4), bit 0 set to use it   11 interrupt enable   15 LEDs
//     read:     0-3 response words   4 command wait count   5 status   6,7 the command packet   8 data wait count
//               9 transfer count   12 card detect (1: no card)   13 buffer transfer address   14 interrupt status
//               {no card, card, data finished, command finished}   16-27 what was written to 0-11
//   addr[11] = 1: the buffer, 512 doublewords (addr[8:0]).
// DMA (register 10, bit 0): the data goes straight between the card and main memory, through the SoC's device
// port into the cache (legend64_soc x_*: the port the Ethernet MAC uses), so what the card's data and the
// processor see is one memory, and a transfer is not held to the buffer's eight blocks. The controller hands
// over or asks for a 32-bit word at a time; each is one access of the port, and the SD clock is held (low:
// the pad high) for as long as that takes -- a line fetched from the memory, the MAC first -- so nothing is
// lost and nothing needs a FIFO. With bit 0 clear the data is in the buffer, as in periph_soc.sv.
// What differs from periph_soc.sv, and why:
//   * the SD clock is the system clock divided (as lowRISC's sd_clock_divider, which its earlier systems
//     had, with a way to hold it) and not a clock generator reprogrammed through register 1 and register 10:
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
module sd_periph (
    input  wire         clk,
    input  wire         rst,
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
   wire        wr_reg = go && we && |be && !addr[11];
   wire        buf_en = go && addr[11];
   wire [7:0]  buf_we = (buf_en && we) ? be : 8'h00;

   // ---- registers, system clock
   reg [1:0]   sd_align_reg;
   reg [7:0]   sd_div_reg;
   reg [31:0]  sd_cmd_arg_reg, sd_cmd_timeout_reg;
   reg [5:0]   sd_cmd_i_reg;
   reg [2:0]   sd_data_start_reg, sd_cmd_setting_reg;
   reg         sd_cmd_start_reg;
   reg         sd_reset, sd_clk_rst, sd_data_rst, sd_cmd_rst;
   reg [15:0]  sd_blkcnt_reg;
   reg [11:0]  sd_blksize_reg;
   reg [3:0]   sd_irq_en_reg, sd_irq_stat_reg;
   reg [31:0]  sd_dma_reg;                  // the data's address in main memory; bit 0: DMA
   reg         sd_detect_reg;
   wire [31:0] sd_status;

   always @(posedge clk)
     if (rst)
       begin
          sd_align_reg <= 0; sd_div_reg <= 8'd255; sd_cmd_arg_reg <= 0; sd_cmd_i_reg <= 0;
          sd_data_start_reg <= 0; sd_cmd_setting_reg <= 0; sd_cmd_start_reg <= 0;
          sd_reset <= 0; sd_clk_rst <= 0; sd_data_rst <= 0; sd_cmd_rst <= 0;
          sd_blkcnt_reg <= 0; sd_blksize_reg <= 0; sd_cmd_timeout_reg <= 0;
          sd_irq_stat_reg <= 0; sd_irq_en_reg <= 0; irq <= 0; to_led <= 0; sd_dma_reg <= 0;
       end
     else
       begin
          sd_irq_stat_reg <= {~sd_detect_reg, sd_detect_reg, sd_status[10], sd_status[8]};
          irq <= |(sd_irq_en_reg & sd_irq_stat_reg);
          if (wr_reg)
            case (addr[3:0])
              0: sd_align_reg <= wdata[1:0];
              1: sd_div_reg <= wdata[7:0];
              2: sd_cmd_arg_reg <= wdata[31:0];
              3: sd_cmd_i_reg <= wdata[5:0];
              4: {sd_data_start_reg, sd_cmd_setting_reg} <= wdata[5:0];
              5: sd_cmd_start_reg <= wdata[0];
              6: {sd_reset, sd_clk_rst, sd_data_rst, sd_cmd_rst} <= wdata[3:0];
              7: sd_blkcnt_reg <= wdata[15:0];
              8: sd_blksize_reg <= wdata[11:0];
              9: sd_cmd_timeout_reg <= wdata[31:0];
              10: sd_dma_reg <= {wdata[31:2], 1'b0, wdata[0]};
              11: sd_irq_en_reg <= wdata[3:0];
              15: to_led <= wdata[21:0];
              default:;
            endcase
       end

   // ---- the SD clock: the divided clock, running only while it is switched on (register 6, bit 2)
   // (and held low while a word of a DMA transfer is on its way: sd_hold, below)
   wire        sd_clk, sd_hold, sd_rise;
   sd_periph_clk sd_clk_div (.CLK(clk), .DIVIDER(sd_div_reg), .RST(rst || !sd_clk_rst), .HOLD(sd_hold), .SD_CLK(sd_clk), .RISE(sd_rise));

   // ---- the registers in the SD clock's domain (the software writes them, then starts)
   reg [2:0]   sd_data_start, sd_cmd_setting;
   reg [1:0]   sd_align;
   reg [15:0]  sd_blkcnt;
   reg [11:0]  sd_blksize;
   reg [5:0]   sd_cmd_i_s;
   reg [31:0]  sd_cmd_arg, sd_cmd_timeout;
   reg         sd_cmd_start;
   always @(posedge sd_clk)
     begin
        sd_align <= sd_align_reg;
        sd_cmd_arg <= sd_cmd_arg_reg;
        sd_cmd_i_s <= sd_cmd_i_reg;
        {sd_data_start, sd_cmd_setting} <= {sd_data_start_reg, sd_cmd_setting_reg};
        sd_cmd_start <= sd_cmd_start_reg;
        sd_blkcnt <= sd_blkcnt_reg;
        sd_blksize <= sd_blksize_reg;
        sd_cmd_timeout <= sd_cmd_timeout_reg;
     end

   // ---- the card's lines in
   reg [1:0]   cmd_sync;
   reg [3:0]   dat_sync0, dat_sync1;
   reg         cmd_cap;
   reg [3:0]   dat_cap;
   always @(posedge clk)
     begin
        cmd_sync  <= {cmd_sync[0], sd_cmd_i};
        dat_sync0 <= sd_dat_i;
        dat_sync1 <= dat_sync0;
        // what the card sent on the SD clock that is ending, for the controller to take in the one beginning
        if (sd_rise) begin cmd_cap <= cmd_sync[1]; dat_cap <= dat_sync1; end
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
       .sd_clk     (sd_clk),
       .cmd_rst    (~(sd_cmd_rst&rstn)),
       .data_rst   (~(sd_data_rst&rstn)),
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
   assign sd_clk_o  = ~sd_clk;
   assign sd_clk_oe = sd_clk_rst;
   assign sd_cmd_o  = cmd_to_mem;
   assign sd_cmd_oe = cmd_oe;
   assign sd_dat_o  = cmd0_hold ? 4'hf : dat_to_mem;
   assign sd_dat_oe = dat_oe || cmd0_hold;

   // ---- the buffer, 512 doublewords: the SD side on the falling edge of the SD clock, the processor's on clk
   reg         sd_xfr_addr_prev;
   always @(negedge sd_clk) if (tx_rd) sd_xfr_addr_prev <= sd_xfr_addr[0];
   wire [63:0] douta, doutb;
   wire [31:0] swapbein = {data_in_rx[7:0], data_in_rx[15:8], data_in_rx[23:16], data_in_rx[31:24]};
   wire        dma = sd_dma_reg[0];
   wire [7:0]  rx_wr = (rx_wr_en && !dma) ? (sd_xfr_addr[0] ? 8'hF0 : 8'h0F) : 8'h00;
   reg  [31:0] dma_tx_q;                    // the word the controller is sending, as it was in memory
   assign data_out_tx = dma ? {dma_tx_q[7:0], dma_tx_q[15:8], dma_tx_q[23:16], dma_tx_q[31:24]}
                      : sd_xfr_addr_prev ? {douta[39:32], douta[47:40], douta[55:48], douta[63:56]}
                                         : {douta[7:0], douta[15:8], douta[23:16], douta[31:24]};
   sd_periph_buf sd_buf (
       .clka(sd_clk), .ena(tx_rd | rx_wr_en), .wea(rx_wr), .addra(sd_xfr_addr[9:1]), .dina({swapbein, swapbein}), .douta(douta),
       .clkb(clk), .enb(buf_en), .web(buf_we), .addrb(addr[8:0]), .dinb(wdata), .doutb(doutb));

   // ---- DMA. The controller's two strobes are taken where the buffer takes them, on the falling edge of the
   // SD clock: a word received (rx_wr_en) is kept and flagged, a word asked for (tx_rd) is handed over from
   // the one fetched ahead and the next is fetched. Each flag holds the SD clock low until the system-clock
   // side has done its access, so the controller's next rising edge -- the only place it can produce or ask
   // for another word -- comes after it. The words' place: the address in register 10 plus four times their
   // number in the transfer, counted here from the data engine's reset (the buffer's own counter wraps at 4 KiB).
   reg         rx_tgl, tx_tgl;
   reg  [31:0] dma_rx_q;
   reg  [31:0] dma_tx_word;                 // the word fetched ahead
   always @(negedge sd_clk or posedge rst)
     if (rst) begin rx_tgl <= 1'b0; tx_tgl <= 1'b0; end
     else
       begin
          if (rx_wr_en && dma) begin dma_rx_q <= swapbein; rx_tgl <= ~rx_tgl; end
          if (tx_rd && dma) begin dma_tx_q <= dma_tx_word; tx_tgl <= ~tx_tgl; end
       end
   reg         rx_seen, tx_seen, tx_have, x_busy, x_rd_wait, x_is_tx;
   reg  [27:0] dma_idx;                     // words done
   wire        dma_wr   = sd_data_start_reg[0];                    // memory to card
   wire        dma_run  = dma && sd_data_rst && sd_clk_rst;
   wire        rx_pend  = rx_tgl != rx_seen;
   wire        tx_pend  = tx_tgl != tx_seen;
   wire        tx_need  = dma_run && dma_wr && (!tx_have || tx_pend);
   assign sd_hold = dma && (rx_pend || tx_need);
   wire [31:0] dma_addr = {sd_dma_reg[31:2], 2'b00} + {2'b00, dma_idx, 2'b00} + ((tx_pend && !rx_pend) ? 32'd4 : 32'd0);
   reg  [29:0] x_addr_q;
   reg         x_we_q;
   assign x_req   = x_busy && !x_rd_wait;
   assign x_we    = x_we_q;
   assign x_addr  = x_addr_q;
   assign x_wdata = {dma_rx_q, dma_rx_q};
   assign x_be    = x_addr_q[2] ? 8'hF0 : 8'h0F;
   always @(posedge clk)
     if (rst || !dma_run)
       begin
          rx_seen <= rx_tgl; tx_seen <= tx_tgl; tx_have <= 1'b0; x_busy <= 1'b0; x_rd_wait <= 1'b0; dma_idx <= 0;
       end
     else if (!x_busy)
       begin
          if (rx_pend) begin x_busy <= 1'b1; x_we_q <= 1'b1; x_addr_q <= dma_addr[29:0]; end
          else if (tx_need)
            begin
               // the word after the one just handed over (or the first)
               x_busy <= 1'b1; x_we_q <= 1'b0; x_addr_q <= dma_addr[29:0];
               if (tx_pend) begin tx_seen <= tx_tgl; dma_idx <= dma_idx + 1; end
               tx_have <= 1'b0;
            end
       end
     else if (x_we_q)
       begin
          if (x_gnt) begin x_busy <= 1'b0; rx_seen <= rx_tgl; dma_idx <= dma_idx + 1; end
       end
     else
       begin
          if (x_gnt) x_rd_wait <= 1'b1;
          if (x_rd_wait && x_rvalid)
            begin
               x_busy <= 1'b0; x_rd_wait <= 1'b0; tx_have <= 1'b1;
               dma_tx_word <= x_addr_q[2] ? x_rdata[63:32] : x_rdata[31:0];
            end
       end

   // ---- status and responses back to the system clock
   reg [133:0] sd_cmd_response_reg;
   reg [31:0]  sd_status_reg, sd_cmd_wait_reg, sd_data_wait_reg;
   reg [47:0]  sd_cmd_packet_reg;
   reg [15:0]  sd_transf_cnt_reg;
   reg [9:0]   sd_xfr_addr_reg;
   reg [31:0]  sd_cmd_resp_sel;
   always @(posedge clk)
     begin
        sd_status_reg <= sd_status;
        sd_cmd_response_reg <= sd_cmd_response;
        sd_cmd_wait_reg <= sd_cmd_wait;
        sd_data_wait_reg <= sd_data_wait;
        sd_cmd_packet_reg <= sd_cmd_packet;
        sd_transf_cnt_reg <= sd_transf_cnt;
        sd_xfr_addr_reg <= sd_xfr_addr;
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
       9: sd_cmd_resp_sel = {16'b0, sd_transf_cnt_reg};
      12: sd_cmd_resp_sel = {31'b0, sd_detect_reg};
      13: sd_cmd_resp_sel = {22'b0, sd_xfr_addr_reg};
      14: sd_cmd_resp_sel = {28'b0, sd_irq_stat_reg};
      16: sd_cmd_resp_sel = {30'b0, sd_align_reg};
      17: sd_cmd_resp_sel = {24'b0, sd_div_reg};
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
      default: sd_cmd_resp_sel = 32'HDEADBEEF;
     endcase

   always @(posedge clk)
     if (rst) begin busy <= 1'b0; ack <= 1'b0; end
     else
       begin
          busy <= go;
          if (busy) begin ack <= 1'b1; rdata <= addr[11] ? doutb : {32'b0, sd_cmd_resp_sel}; end
          if (!req) ack <= 1'b0;
       end
endmodule

// The SD clock: CLK / (2 * (DIVIDER + 1)) through a clock buffer, as lowRISC's sd_clock_divider, and held low
// while HOLD is set (it finishes a high phase first).
module sd_periph_clk (
    input  wire       CLK,
    input  wire [7:0] DIVIDER,
    input  wire       RST,
    input  wire       HOLD,
    output wire       SD_CLK,
    output wire       RISE       // the clock rises at the end of this cycle of CLK
);
   reg [7:0] ClockDiv;
   reg       SD_CLK_O;
   BUFG SD_CLK_buf_inst (.O(SD_CLK), .I(SD_CLK_O));
   assign RISE = !RST && ClockDiv == DIVIDER && !SD_CLK_O && !HOLD;
   always @(posedge CLK or posedge RST)
     if (RST) begin ClockDiv <= 8'b0000_0000; SD_CLK_O <= 0; end
     else if (ClockDiv == DIVIDER)
       begin
          if (!(HOLD && !SD_CLK_O)) begin ClockDiv <= 0; SD_CLK_O <= ~SD_CLK_O; end
       end
     else ClockDiv <= ClockDiv + 8'h1;
endmodule

// The buffer: a true dual-port memory of 512 doublewords with byte write enables, port A on the falling edge
// of its clock. Both ports read the old contents on a write, with the output registered once.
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
          .IS_CLKARDCLK_INVERTED(1'b1),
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
   always @(negedge clka) if (ena) begin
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
