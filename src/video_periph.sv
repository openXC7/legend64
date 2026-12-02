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
// With `fb` the access is to the frame buffer of the graphics (register 0 bit 0 shows it): 1024 x 768 bytes, a
// pixel each, the doubleword `fb_addr` holding eight.
// The pixel clock is the system clock. fstore2 comes out of reset set for 1024 x 768 at 70 Hz with a 75 MHz
// clock; for another clock the registers want other numbers.
`default_nettype none
module video_periph #(
    parameter int unsigned CLK_HZ = 75_000_000
) (
    input  wire         clk,
    input  wire         rst,
    // the register port
    input  wire         req,
    input  wire         we,
    input  wire  [11:0] addr,        // doubleword index
    input  wire         fb,          // the access is to the frame buffer, at
    input  wire  [16:0] fb_addr,     // this doubleword
    input  wire  [7:0]  be,
    input  wire  [63:0] wdata,
    output reg          ack,
    output reg   [63:0] rdata,
    // the ADV7511 and the I2C bus it is set up over
    output wire  [35:0] hdmi_d,
    output wire         hdmi_de, hdmi_hsync, hdmi_vsync,
    output wire         hdmi_clk,
    output wire         scl_t,       // 1: released (pulled up), 0: driven low
    output wire         sda_t,
    input  wire         sda_i
);
   // ---- the bus: one access in three cycles (the text answers in the second, the frame buffer in the third)
   reg         busy, busy2;
   wire        go = req && !ack && !busy && !busy2;
   wire [63:0] q, fb_q;
   always @(posedge clk)
     if (rst) begin busy <= 1'b0; busy2 <= 1'b0; ack <= 1'b0; end
     else begin
        busy <= go;
        busy2 <= busy;
        if (busy2) begin ack <= 1'b1; rdata <= fb ? fb_q : q; end
        if (!req) ack <= 1'b0;
     end

   wire [7:0]  red, green, blue;
   wire        hsyn, vsyn, de;
   fstore2 the_fstore (
       .clk(clk), .irst(rst), .red(red), .green(green), .blue(blue), .vsyn(vsyn), .hsyn(hsyn), .de(de),
       .doutb(q), .dinb(wdata), .addrb({addr, 3'b000}), .web((go && we) ? be : 8'h00), .enb(go && !fb),
       .fb_en(go && fb), .fb_addr(fb_addr), .fb_q(fb_q));

   hdmi_adv7511 #(.CLK_HZ(CLK_HZ)) u_hdmi (
       .clk(clk), .rst(rst), .vid_r(red), .vid_g(green), .vid_b(blue), .vid_hsync(hsyn), .vid_vsync(vsyn), .vid_de(de),
       .hdmi_d(hdmi_d), .hdmi_de(hdmi_de), .hdmi_hsync(hdmi_hsync), .hdmi_vsync(hdmi_vsync), .hdmi_clk(hdmi_clk),
       .scl_t(scl_t), .sda_t(sda_t), .sda_i(sda_i));
endmodule
`default_nettype wire
