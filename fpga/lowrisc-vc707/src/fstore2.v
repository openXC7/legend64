/*
Copyright 2015-2017 University of Cambridge
Copyright and related rights are licensed under the Solderpad Hardware
License, Version 0.51 (the “License”); you may not use this file except in
compliance with the License. You may obtain a copy of the License at
http://solderpad.org/licenses/SHL-0.51. Unless required by applicable law
or agreed to in writing, software, hardware and materials distributed under
this License is distributed on an “AS IS” BASIS, WITHOUT WARRANTIES OR
CONDITIONS OF ANY KIND, either express or implied. See the License for the
specific language governing permissions and limitations under the License.
*/

// A simple monitor (LCD display) driver with glass TTY behaviour in text mode
//
// This board's copy of src/main/verilog/fstore2.v, for a digital (HDMI) output on a pixel clock of its own. The text
// memory (128 columns of 16-bit cells: character, foreground, background), the registers and their numbers, the
// palette and the writable font are as there. What differs:
//   * two clocks, the bus's (clk) and the pixel clock (pclk: 148.5 MHz from an MMCM of its own, whatever the
//     system clock is), each side of the memories on the rising edge of its own (there the bus side was on the
//     falling edge of another clock). The registers and the palettes are written on the bus's clock and read
//     on the pixel clock as they stand: they are set and then left, and a picture made while one changes is
//     wrong for a moment;
//   * `de`, the data enable a digital output needs, and all of red, green, blue, the syncs and de leave
//     together, the same number of clocks after the counters they come from. The bit of the character and
//     its colours are taken from the same cell (there the leftmost pixel of a cell was the cell before's);
//   * the horizontal sync is from pixel hstart to pixel hsyn, the vertical sync from the end of line vstart
//     to the end of line vsyn (register 9, unused there, where the sync was one line long);
//   * register 18: bit 0 the horizontal sync is low when active, bit 1 the vertical sync likewise, bit 2
//     every line is a row of the font (there, and here with the bit clear, each row is shown on two lines);
//   * the memories are inferred, the font memory with the font lowRISC's software loads into it (font.vh; there
//     the memory began with rachelset.v's, whose capitals stand higher than its small letters), the text with spaces, the palette with the PC's sixteen colours; and the registers come out of reset
//     set for 1920 x 1080 at 60 Hz with a 148.5 MHz clock (CEA-861: 2200 x 1125 in all, both syncs high), 120
//     columns and 45 rows of 16 x 24 cells (each pixel of the font two clocks wide and two lines high; the
//     text memory's rows are 128 cells as ever, the last eight of each not shown): there is a picture, and what
//     is written to the text memory is seen, without any software setting it up.
//   * graphics (GRAPHICS = 1): register 0 bit 0 shows, in place of the text, a picture of
//     1920 x 1080 pixels of 24 bits each, which is not kept here: this module says which pixel it wants (g_x, g_y)
//     and is given its colour six clocks later (g_rgb), by fb_ddr.sv, which keeps the picture in the main
//     memory. The text and its registers are kept meanwhile. All of the picture leaves seven clocks after its
//     counters. (Before, the picture was a frame buffer of block memories here, a byte a pixel through a
//     palette of 256 colours: registers 256 to 511, which are no more.)
// A line is hstop + 2 clocks and a frame vstop + 2 lines, as there.

module fstore2 #(
               parameter          GRAPHICS = 1
               ) (
               input wire         clk,     // the bus's clock
               input wire         irst,
               input wire         pclk,    // the pixel clock
               input wire         prst,
               output reg [7:0]   red,
               output reg [7:0]   green,
               output reg [7:0]   blue,
               output reg         vsyn,
               output reg         hsyn,
               output reg         de,

               output wire [63:0] doutb,
               input wire [63:0]  dinb,
               input wire [14:0]  addrb,
               input wire [7:0]   web,
               input wire         enb,
               // the graphics (fb_ddr.sv): the pixel now counted, column g_x of scan line g_y, whose colour is
               // wanted six clocks later; g_line_tgl turns over as a scan line of the picture begins,
               // g_frame_tgl when the last has been shown; graphics_on (on clk) is register 0 bit 0
               output reg [10:0]  g_x,
               output reg [10:0]  g_y,
               output reg         g_line_tgl,
               output reg         g_frame_tgl,
               output wire        graphics_on,
               input wire [23:0]  g_rgb
               );

   integer                       i;

   reg                           hstop, vstart, vstop, hs0, vs0;
   reg [12:6]                    offhreg, offhreg1;
   reg [5:3]                     offpixel, offpixel1, offpixel2;
   reg [11:5]                    offvreg;
   reg [4:1]                     vrow;
   reg [4:0]                     divreg, hdiv;
   reg [6:0]                     xcursor, ycursor, cursorvreg;
   reg [11:0]                    hstartreg, hsynreg, hstopreg, vstartreg, vsynreg,
                                 vstopreg, vpixstartreg,
                                 vpixstopreg, hpixstartreg, hpixstopreg, hpixreg, vpixreg;
   reg [2:0]                     modereg;
   reg [63:0]                    dout, dout0;
   wire [15:0]                   dout16 = dout >> {offhreg1[7:6],4'b0000};
   reg [15:0]                    dout16_1;
   wire                          cursor = (offvreg[10:5] == ycursor[5:0]) && (offhreg[12:6] == xcursor[6:0]) && (vrow==cursorvreg[3:0]);
   reg                           cursor1, cursor2;

   reg [11:0]                    hreg, vreg;

   reg                           bitmapped_pixel, bitmapped_pixel1, addrb14;
   reg                           hs1, vs1, hs3, vs3, hs4, vs4, hs5, vs5, hs6, vs6, bm3, bm4, bm5, bm6, graphics;
   reg [23:0]                    tcol3, tcol4, tcol5, tcol6;
   assign graphics_on = graphics;

   reg [23:0]                    palette[0:15];

   // ---- the text: 2048 doublewords, four cells in each; the pixel side reads, the bus side reads and writes
   reg [63:0]                    text[0:2047];
   wire                          text_en = enb & ~addrb[14];
   initial for (i = 0; i < 2048; i = i + 1) text[i] = 64'h0f20_0f20_0f20_0f20;
   always @(posedge pclk) dout <= text[{offvreg[10:5],offhreg[12:8]}];
   always @(posedge clk)
     if (text_en)
       begin
          for (i = 0; i < 8; i = i + 1)
            if (web[i]) text[addrb[13:3]][i*8 +: 8] <= dinb[i*8 +: 8];
          dout0 <= text[addrb[13:3]];
       end

   initial
     begin
        palette[0]  = 24'h000000; palette[1]  = 24'h0000AA; palette[2]  = 24'h00AA00; palette[3]  = 24'h00AAAA;
        palette[4]  = 24'hAA0000; palette[5]  = 24'hAA00AA; palette[6]  = 24'hAA5500; palette[7]  = 24'hAAAAAA;
        palette[8]  = 24'h555555; palette[9]  = 24'h5555FF; palette[10] = 24'h55FF55; palette[11] = 24'h55FFFF;
        palette[12] = 24'hFF5555; palette[13] = 24'hFF55FF; palette[14] = 24'hFFFF55; palette[15] = 24'hFFFFFF;
     end

   always @(posedge clk)
     begin
        if (web && enb && addrb[14] && ~addrb[13] && ~addrb[11] && addrb[8])
          palette[addrb[6:3]] <= dinb[23:0];
        if (irst)
          begin
             cursorvreg <= 10;
             xcursor <= 0;
             ycursor <= 0;
             hstartreg <= 1920+88;
             hsynreg <= 1920+88+44;
             hstopreg <= 2200-2;
             vstartreg <= 1080+4-1;
             vsynreg <= 1080+4+5-1;
             vstopreg <= 1125-2;
             vpixstartreg <= 0;
             vpixstopreg <= 1080;
             hpixstartreg <= 0;
             hpixstopreg <= 1920;
             hpixreg <= 7;
             vpixreg <= 11;
             divreg <= 1;
             modereg <= 3'b000;
             graphics <= 0;
          end
        else if (web && enb && addrb[14] && ~addrb[13] && ~addrb[11])
          casez (addrb[8:3])
            6'd0: graphics <= dinb[0] && GRAPHICS;
            6'd1: cursorvreg <= dinb[6:0];
            6'd2: xcursor <= dinb[6:0];
            6'd3: ycursor <= dinb[6:0];
            6'd4: hstartreg <= dinb[11:0];
            6'd5: hsynreg <= dinb[11:0];
            6'd6: hstopreg <= dinb[11:0];
            6'd7: vstartreg <= dinb[11:0];
            6'd8: vstopreg <= dinb[11:0];
            6'd9: vsynreg <= dinb[11:0];
            6'd11: vpixstartreg <= dinb[11:0];
            6'd12: vpixstopreg <= dinb[11:0];
            6'd13: hpixstartreg <= dinb[11:0];
            6'd14: hpixstopreg <= dinb[11:0];
            6'd15: hpixreg <= dinb[11:0];
            6'd16: vpixreg <= dinb[11:0];
            6'd17: divreg <= dinb[3:0];
            6'd18: modereg <= dinb[2:0];
            default:;
          endcase
        addrb14 <= addrb[14];
     end

   wire [7:0] pixels_out, fout;
   wire       pixel = pixels_out[3'd7 ^ offpixel2] || cursor2;
   wire [23:0] colour = palette[pixel ? dout16_1[11:8] : {1'b0, dout16_1[14:12]}];

   always @(posedge pclk)
   if (prst)
     begin
        hreg <= 0;
        hs0 <= 0;
        hstop <= 0;
        vreg <= 0;
        vstart <= 0;
        vs0 <= 0;
        vstop <= 0;
        red <= 0;
        green <= 0;
        blue <= 0;
        de <= 0;
        hsyn <= 0;
        vsyn <= 0;
        hs1 <= 0;
        vs1 <= 0;
        bitmapped_pixel <= 0;
        bitmapped_pixel1 <= 0;
        offhreg <= 0;
        offvreg <= 0;
        offpixel <= 0;
        vrow <= 0;
        hdiv <= 0;
        g_x <= 0;
        g_y <= 0;
        g_line_tgl <= 0;
        g_frame_tgl <= 0;
        hs3 <= 0; vs3 <= 0; hs4 <= 0; vs4 <= 0; hs5 <= 0; vs5 <= 0; hs6 <= 0; vs6 <= 0;
        bm3 <= 0; bm4 <= 0; bm5 <= 0; bm6 <= 0;
     end
   else
     begin
        // the counters. offhreg and offpixel are the place in the text of the pixel hreg counts now; whether
        // it is one of the text's, and the syncs, are known a clock after
        hreg <= (hstop) ? 0: hreg + 1;
        hs0 <= hreg >= hstartreg && hreg < hsynreg;
        hstop <= hreg == hstopreg;
        if (hstop) begin
           if (vstop)
             begin
                vreg <= 0;
             end
           else
             vreg <= vreg + 1;
           vstart <= vreg == vstartreg;
           if (vreg == vstartreg) vs0 <= 1; else if (vreg == vsynreg) vs0 <= 0;
           vstop <= vreg == vstopreg;
           if (vreg == vpixstopreg) g_frame_tgl <= ~g_frame_tgl;      // (the line after the picture's last has ended)
        end

        if (vreg >= vpixstartreg && vreg < vpixstopreg)
          begin
             if (hreg >= hpixstartreg && hreg < hpixstopreg)
               begin
                  if (hdiv == divreg)
                    begin
                       if (offpixel == hpixreg[2:0])
                         begin
                            offpixel <= 0;
                            offhreg <= offhreg+1;
                         end
                       else
                         offpixel <= offpixel+1;
                       hdiv <= 0;
                    end
                  else
                    hdiv <= hdiv + 1;
                  bitmapped_pixel <= 1;
                  g_x <= g_x + 1;
                  if (!bitmapped_pixel) g_line_tgl <= ~g_line_tgl;
               end
             else
               begin
                  hdiv <= 0;
                  offpixel <= 0;
                  offhreg <= 0;
                  g_x <= 0;
                  if (hstop) g_y <= g_y + 1;
                  if (hstop & (vreg[0] | modereg[2]))
                    begin
                       if (vrow == vpixreg[3:0])
                         begin
                            vrow <= 0;
                            offvreg <= offvreg+1;
                         end
                       else
                         begin
                            vrow <= vrow + 1;
                         end
                    end
                  bitmapped_pixel <= 0;
               end
          end
        else
          begin
             vrow <= 0;
             offvreg <= 0;
             g_x <= 0;
             g_y <= 0;
             bitmapped_pixel <= 0;
          end

        // two clocks for the cell and then the font to be read, one for the colour, and two to wait for the
        // graphics, whose colour comes six clocks after its pixel was counted. Either way a pixel leaves seven
        // clocks after hreg counted it
        offhreg1 <= offhreg;
        offpixel1 <= offpixel;
        offpixel2 <= offpixel1;
        dout16_1 <= dout16;
        bitmapped_pixel1 <= bitmapped_pixel;
        cursor1 <= cursor;
        cursor2 <= cursor1;
        hs1 <= hs0;
        vs1 <= vs0;

        tcol3 <= bitmapped_pixel1 ? colour : 24'b0;
        tcol4 <= tcol3; tcol5 <= tcol4; tcol6 <= tcol5;
        bm3 <= bitmapped_pixel1;
        bm4 <= bm3; bm5 <= bm4; bm6 <= bm5;
        hs3 <= hs1; hs4 <= hs3; hs5 <= hs4; hs6 <= hs5;
        vs3 <= vs1; vs4 <= vs3; vs5 <= vs4; vs6 <= vs5;

        {red, green, blue} <= graphics ? (bm6 ? g_rgb : 24'b0) : tcol6;
        de <= bm6;
        hsyn <= hs6 ^ modereg[0];
        vsyn <= vs6 ^ modereg[1];
     end

   reg [3:0]  faddr;

   always @(web)
     case(web)
       8'h01: faddr = 0;
       8'h02: faddr = 1;
       8'h04: faddr = 2;
       8'h08: faddr = 3;
       8'h10: faddr = 4;
       8'h20: faddr = 5;
       8'h40: faddr = 6;
       8'h80: faddr = 7;
       default: faddr = 8;
   endcase // case (web)

   assign doutb = addrb14 ? {fout,fout,fout,fout,fout,fout,fout,fout} : dout0;
   wire [7:0] font_in = dinb >> {faddr[2:0],3'b000};

   // ---- the font: 128 characters of 16 rows, read with the cell's character one clock after the cell
   // (there: chargen_7x5_rachel); written and read back from the bus a byte at a time
`include "font.vh"
   reg [7:0]  font[0:2047];
   reg [7:0]  font_q, font_b;
   wire [10:0] font_addr = {addrb[10:3],faddr[2:0]};
   initial for (i = 0; i < 2048; i = i + 1) font[i] = FONT[i*8 +: 8];
   always @(posedge pclk) font_q <= font[{dout16[6:0], vrow}];
   always @(posedge clk)
     if (enb & addrb[14] & addrb[13])
       begin
          if (~faddr[3]) font[font_addr] <= font_in;
          font_b <= font[font_addr];
       end
   assign pixels_out = font_q;
   assign fout = font_b;

endmodule
