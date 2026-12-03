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
// This board's copy of src/main/verilog/fstore2.v, for a digital (HDMI) output on the system clock. The text
// memory (128 columns of 16-bit cells: character, foreground, background), the registers and their numbers, the
// palette and the writable font are as there. What differs:
//   * one clock: the pixel clock is the bus clock, and both sides of the memories are on its rising edge
//     (there the bus side was on the falling edge of another clock);
//   * `de`, the data enable a digital output needs, and all of red, green, blue, the syncs and de leave
//     together, the same number of clocks after the counters they come from. The bit of the character and
//     its colours are taken from the same cell (there the leftmost pixel of a cell was the cell before's);
//   * the horizontal sync is from pixel hstart to pixel hsyn, the vertical sync from the end of line vstart
//     to the end of line vsyn (register 9, unused there, where the sync was one line long);
//   * register 18: bit 0 the horizontal sync is low when active, bit 1 the vertical sync likewise, bit 2
//     every line is a row of the font (there, and here with the bit clear, each row is shown on two lines);
//   * the memories are inferred, the font memory with the font lowRISC's software loads into it (font.vh; there
//     the memory began with rachelset.v's, whose capitals stand higher than its small letters), the text with spaces, the palette with the PC's sixteen colours; and the registers come out of reset
//     set for 1024 x 768 at 70 Hz with a 75 MHz clock (VESA: 1328 x 806 in all, both syncs low), 128 columns
//     and 32 rows of 8 x 24 cells: there is a picture, and what is written to the text memory is seen,
//     without any software setting it up.
//   * graphics (GRAPHICS = 1), after the frame buffer of lowRISC's later systems (lowrisc-chip, branch
//     ariane-v0.7: fpga/src/fstore2.sv), here with a byte for every pixel of the picture: register 0 bit 0
//     shows, in place of the text, a frame buffer of 1024 x 768 bytes (fb_ram.sv; the pixel at (x, y) is byte
//     1024 y + x), each byte one of 256 colours (0xRRGGBB, written at doubleword 256 + n of the registers).
//     The text and its registers are kept meanwhile. All of the picture leaves five clocks after its counters.
// A line is hstop + 2 clocks and a frame vstop + 2 lines, as there.

module fstore2 #(
               parameter          GRAPHICS = 1
               ) (
               input wire         clk,
               input wire         irst,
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
               // the frame buffer, a doubleword of eight pixels at fb_addr; fb_q two clocks after fb_en
               input wire         fb_en,
               input wire [16:0]  fb_addr,
               output wire [63:0] fb_q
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
   reg                           hs1, vs1, hs3, vs3, hs4, vs4, bm3, bm4, graphics;
   reg [23:0]                    tcol3, tcol4, gcol4;
   reg [9:0]                     gx, gy;
   reg [2:0]                     gx1, gx2;
   reg [7:0]                     pix8;
   wire [63:0]                   fb_dout;

   reg [23:0]                    palette[0:15];
   reg [23:0]                    gpalette[0:255];   // (the graphics' colours; declared before its use above)

   // ---- the text: 2048 doublewords, four cells in each; the pixel side reads, the bus side reads and writes
   reg [63:0]                    text[0:2047];
   wire                          text_en = enb & ~addrb[14];
   initial for (i = 0; i < 2048; i = i + 1) text[i] = 64'h0f20_0f20_0f20_0f20;
   always @(posedge clk) dout <= text[{offvreg[10:5],offhreg[12:8]}];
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
             hstartreg <= 1024+24;
             hsynreg <= 1024+24+136;
             hstopreg <= 1328-2;
             vstartreg <= 768+3-1;
             vsynreg <= 768+3+6-1;
             vstopreg <= 806-2;
             vpixstartreg <= 0;
             vpixstopreg <= 768;
             hpixstartreg <= 0;
             hpixstopreg <= 1024;
             hpixreg <= 7;
             vpixreg <= 11;
             divreg <= 0;
             modereg <= 3'b011;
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

   always @(posedge clk)
   if (irst)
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
        gx <= 0;
        gy <= 0;
        hs3 <= 0; vs3 <= 0; hs4 <= 0; vs4 <= 0; bm3 <= 0; bm4 <= 0;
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
                  gx <= gx + 1;
               end
             else
               begin
                  hdiv <= 0;
                  offpixel <= 0;
                  offhreg <= 0;
                  gx <= 0;
                  if (hstop) gy <= gy + 1;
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
             gx <= 0;
             gy <= 0;
             bitmapped_pixel <= 0;
          end

        // two clocks for the cell and then the font to be read, one for the colour; in graphics two for the
        // frame buffer, one for the pixel's byte, one for its colour. Either way a pixel leaves five clocks
        // after hreg counted it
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
        tcol4 <= tcol3;
        gx1 <= gx[2:0];
        gx2 <= gx1;
        pix8 <= fb_dout >> {gx2, 3'b000};
        gcol4 <= bm3 ? gpalette[pix8] : 24'b0;
        bm3 <= bitmapped_pixel1;
        bm4 <= bm3;
        hs3 <= hs1; hs4 <= hs3;
        vs3 <= vs1; vs4 <= vs3;

        {red, green, blue} <= graphics ? gcol4 : tcol4;
        de <= bm4;
        hsyn <= hs4 ^ modereg[0];
        vsyn <= vs4 ^ modereg[1];
     end

   // ---- graphics: the frame buffer and its 256 colours
   always @(posedge clk)
     if (web && enb && addrb[14] && ~addrb[13] && addrb[11])
       gpalette[addrb[10:3]] <= dinb[23:0];
   generate if (GRAPHICS) begin : g_fb
      fb_ram #(.WORDS(98304)) the_fb (.clk(clk), .addra({gy, gx[9:3]}), .douta(fb_dout),
                                     .enb(fb_en), .web(web), .addrb(fb_addr), .dinb(dinb), .doutb(fb_q));
   end else begin : g_nofb
      assign fb_dout = 64'h0;
      assign fb_q = 64'h0;
   end endgenerate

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
   always @(posedge clk) font_q <= font[{dout16[6:0], vrow}];
   always @(posedge clk)
     if (enb & addrb[14] & addrb[13])
       begin
          if (~faddr[3]) font[font_addr] <= font_in;
          font_b <= font[font_addr];
       end
   assign pixels_out = font_q;
   assign fout = font_b;

endmodule
