// See LICENSE for license details (Solderpad Hardware License 0.51, as periph_soc.sv, whose display section this is).
//
// video_periph: lowRISC's text display (fstore2, the display of periph_soc.sv in src/main/verilog) on legend64's
// register port, and its picture on the VC707's HDMI connector (hdmi_adv7511.sv, from the z86 PC's VC707 board).
//
// The processor's side is the register port in its memory form, as sd_periph.sv has it: a doubleword at `addr`
// with byte enables, `req` held until `ack`, `ack` until `req` has gone. `addr` is fstore2's own (in doublewords),
// so what periph_soc.sv had at hid_addr[14:0] with its display selected is here:
//   addr[11] = 0             the text: 128 columns by 64 rows of 16-bit cells, four to a doubleword
//                            (bits 7:0 the character, 11:8 its colour, 14:12 the background's)
//   addr[11:10] = 10         the registers, one in each doubleword (fstore2.v has the list), the palette from 32,
//                            the 256 colours of the graphics from 256
//   addr[11:10] = 11         the font, written a byte at a time: 16 bytes for each of 128 characters (a read
//                            gives the first byte of the doubleword)
// With `fb` the access is to the frame buffer of the graphics (register 0 bit 0 shows it): 1920 x 1080 pixels
// of 32 bits, the doubleword `fb_addr` holding two. The frame buffer is in the main memory (fb_ddr.sv), reached
// through the memory controller's native port (m_*: ddr_share.sv gives the display its turns there); such an
// access takes as long as the memory needs.
// The picture is made on a pixel clock of its own (pclk, with its reset prst: 148.5 MHz from an MMCM in the top
// level), so that it does not change with the system clock; the bus, and the bus's side of the memories, are on
// clk. fstore2 comes out of reset set for 1920 x 1080 at 60 Hz with that clock.
`default_nettype none
module video_periph #(
    parameter int unsigned PIX_HZ = 148_500_000
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         pclk,
    input  wire         prst,
    // the register port
    input  wire         req,
    input  wire         we,
    input  wire  [11:0] addr,        // doubleword index
    input  wire         fb,          // the access is to the frame buffer, at
    input  wire  [20:0] fb_addr,     // this doubleword (bit 20: of the second buffer)
    input  wire  [7:0]  be,
    input  wire  [63:0] wdata,
    output reg          ack,
    output reg   [63:0] rdata,
    // a whole line of the frame buffer at once (with fb; fb_addr[2:0] 0)
    input  wire         fb_wide = 1'b0,
    input  wire  [63:0] fb_wbe = 64'h0,
    input  wire  [511:0] fb_wline = 512'h0,
    output wire  [511:0] fb_rline,
    // the memory controller's native port, for the frame buffer (clk is the controller's clock)
    output wire         m_cmd_valid, m_cmd_we,
    output wire  [23:0] m_cmd_addr,
    input  wire         m_cmd_ready,
    output wire         m_wd_valid,
    output wire  [511:0] m_wd_data,
    output wire  [63:0] m_wd_we,
    input  wire         m_wd_ready,
    input  wire         m_rd_valid,
    input  wire  [511:0] m_rd_data,
    output wire  [7:0]  m_cfg,       // for ddr_share
    // the ADV7511 and the I2C bus it is set up over
    output wire  [35:0] hdmi_d,
    output wire         hdmi_de, hdmi_hsync, hdmi_vsync,
    output wire         hdmi_clk,
    output wire         scl_t,       // 1: released (pulled up), 0: driven low
    output wire         sda_t,
    input  wire         sda_i
);
   // ---- the bus: the text, the registers and the font answer in three cycles; the frame buffer when it has
   // done (fb_done)
   reg         busy, busy2, fb_wait;
   wire        go = req && !ack && !busy && !busy2 && !fb_wait;
   wire [63:0] q, fb_q;
   wire        fb_done;
   always @(posedge clk)
     if (rst) begin busy <= 1'b0; busy2 <= 1'b0; fb_wait <= 1'b0; ack <= 1'b0; end
     else begin
        busy <= go && !fb;
        busy2 <= busy;
        if (go && fb) fb_wait <= 1'b1;
        if (busy2) begin ack <= 1'b1; rdata <= q; end
        if (fb_wait && fb_done) begin fb_wait <= 1'b0; ack <= 1'b1; rdata <= fb_q; end
        if (!req) ack <= 1'b0;
     end

   wire [7:0]  red, green, blue;
   wire        hsyn, vsyn, de;
   wire [10:0] g_x, g_y;
   wire        g_line_tgl, g_frame_tgl, graphics_on;
   wire [23:0] g_rgb;
   fstore2 the_fstore (
       .clk(clk), .irst(rst), .pclk(pclk), .prst(prst), .red(red), .green(green), .blue(blue), .vsyn(vsyn), .hsyn(hsyn), .de(de),
       .doutb(q), .dinb(wdata), .addrb({addr, 3'b000}), .web((go && we && !fb) ? be : 8'h00), .enb(go && !fb),
       .g_x(g_x), .g_y(g_y), .g_line_tgl(g_line_tgl), .g_frame_tgl(g_frame_tgl), .graphics_on(graphics_on), .g_rgb(g_rgb));

   fb_ddr the_fb (
       .clk(clk), .rst(rst), .en(go && fb), .be(we ? be : 8'h00), .addr(fb_addr), .wdata(wdata), .rdata(fb_q), .done(fb_done),
       .wide(fb_wide), .wbe(we ? fb_wbe : 64'h0), .wline(fb_wline), .rline(fb_rline),
       .gfx_on(graphics_on), .cfg(m_cfg),
       .cmd_valid(m_cmd_valid), .cmd_we(m_cmd_we), .cmd_addr(m_cmd_addr), .cmd_ready(m_cmd_ready),
       .wd_valid(m_wd_valid), .wd_data(m_wd_data), .wd_we(m_wd_we), .wd_ready(m_wd_ready),
       .rd_valid(m_rd_valid), .rd_data(m_rd_data),
       .pclk(pclk), .g_x(g_x), .g_y(g_y), .g_line_tgl(g_line_tgl), .g_frame_tgl(g_frame_tgl), .g_rgb(g_rgb));

   hdmi_adv7511 #(.CLK_HZ(PIX_HZ)) u_hdmi (
       .clk(pclk), .rst(prst), .vid_r(red), .vid_g(green), .vid_b(blue), .vid_hsync(hsyn), .vid_vsync(vsyn), .vid_de(de),
       .hdmi_d(hdmi_d), .hdmi_de(hdmi_de), .hdmi_hsync(hdmi_hsync), .hdmi_vsync(hdmi_vsync), .hdmi_clk(hdmi_clk),
       .scl_t(scl_t), .sda_t(sda_t), .sda_i(sda_i));
endmodule
`default_nettype wire
