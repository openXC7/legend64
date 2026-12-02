// See LICENSE for license details.
// Simulation of the text display on its own (video_periph.sv: fstore2 and the ADV7511's side), with the register
// port driven from here as legend64_soc drives it. Text is written and read back, a font byte is changed and
// put back, and then a frame is measured at the pins as the ADV7511 would take it (on the rising edge of its
// clock): the frame's and the line's lengths, the picture's size and place, the syncs; the frame is written to
// +ppm=<file>. Then the I2C set-up is waited for and its messages compared with what the ADV7511 wants first.
//   tb/build_video.sh <output directory>;  <output directory>/video_tb [+ppm=<file>] [+noi2c]
`timescale 1ns / 1ps
module ODDR #(parameter DDR_CLK_EDGE = "SAME_EDGE") (output reg Q, input wire C, CE, D1, D2, R, S);
  always @(posedge C) Q <= D1;
  always @(negedge C) Q <= D2;
endmodule

module tb;
  logic clk = 0, rst = 1;
  always #6.666 clk = ~clk;      // 75 MHz
  logic        req = 0, we = 0;
  logic [11:0] addr = 0;
  logic        fb = 0;
  logic [16:0] fb_addr = 0;
  logic [7:0]  be = 0;
  logic [63:0] wdata = 0;
  wire         ack;
  wire [63:0]  rdata;
  wire [35:0]  hdmi_d;
  wire         hdmi_de, hdmi_hsync, hdmi_vsync, hdmi_clk, scl_t, sda_t;
  video_periph #(.CLK_HZ(75_000_000)) dut (
      .clk, .rst, .req, .we, .addr, .fb, .fb_addr, .be, .wdata, .ack, .rdata,
      .hdmi_d, .hdmi_de, .hdmi_hsync, .hdmi_vsync, .hdmi_clk, .scl_t, .sda_t, .sda_i(1'b0));

  int errors = 0;
  task automatic bus(input bit w, input [11:0] a, input [7:0] b, input [63:0] d, output [63:0] q);
    @(posedge clk); req <= 1; we <= w; addr <= a; fb <= 0; be <= w ? b : 8'h00; wdata <= d;
    do @(posedge clk); while (!ack);
    q = rdata; req <= 0;
    do @(posedge clk); while (ack);
  endtask
  task automatic fbus(input bit w, input [16:0] a, input [7:0] b, input [63:0] d, output [63:0] q);
    @(posedge clk); req <= 1; we <= w; fb_addr <= a; fb <= 1; be <= w ? b : 8'h00; wdata <= d;
    do @(posedge clk); while (!ack);
    q = rdata; req <= 0;
    do @(posedge clk); while (ack);
  endtask
  task automatic cell_wr(input int row, input int col, input [15:0] v);
    logic [63:0] q;
    bus(1, 12'((row * 128 + col) / 4), 8'h03 << (2 * (col % 4)), 64'(v) << (16 * (col % 4)), q);
  endtask
  task automatic text(input int row, input int col, input [7:0] attr, input string s);
    for (int i = 0; i < s.len(); i++) cell_wr(row, col + i, {attr, s[i]});
  endtask
  task automatic check(input string what, input longint got, input longint want);
    if (got !== want) begin errors++; $display("@@ video: %s is %0d, should be %0d", what, got, want); end
  endtask

  // ---- the frame at the pins
  longint n_clk = 0, frame_clk = 0, n_de = 0, line_clk = 0, hs_clk = 0, vs_clk = 0, de_first = 0, hs_first = 0;
  int     de_lines = 0, de_in_line = 0, first_de_col = -1, col = 0, line_len = 0, lines = 0, bad_line = 0, ppm = 0;
  bit     measuring = 0, done = 0, vs_q = 1, hs_q = 1, want_frame = 0, gcheck = 0;
  int     g_bad = 0, g_seen = 0;
  // (graphics: the pixel at (x, y) was written as gpix(x, y), and colour n is n * 0x010203 but for its top bit)
  function automatic [7:0] gpix(input int x, input int y); return 8'(x ^ (y * 3) ^ (x >> 8)); endfunction
  always @(posedge hdmi_clk) begin
    vs_q <= hdmi_vsync; hs_q <= hdmi_hsync;
    if (vs_q && !hdmi_vsync) begin                // the vertical sync begins: a frame from here to here
      if (measuring) begin done = 1; measuring = 0; end
      else if (want_frame && !done) begin measuring = 1; frame_clk = 0; n_de = 0; hs_clk = 0; vs_clk = 0; de_lines = 0; lines = 0; col = 0; de_in_line = 0; end
    end
    if (measuring) begin
      frame_clk++;
      if (!hdmi_vsync) vs_clk++;
      if (!hdmi_hsync) hs_clk++;
      if (hs_q && !hdmi_hsync) begin              // a line from one horizontal sync to the next
        if (lines > 0 && col != 1328) bad_line++;
        if (de_in_line != 0) begin de_lines++; if (de_in_line != 1024) bad_line++; end
        lines++; col = 0; de_in_line = 0;
      end
      col++;
      if (hdmi_de) begin
        if (de_in_line == 0 && first_de_col < 0) first_de_col = col;
        de_in_line++; n_de++;
        if (ppm != 0) $fwrite(ppm, "%0d %0d %0d\n", hdmi_d[35:28], hdmi_d[23:16], hdmi_d[11:4]);
        if (gcheck) begin
          logic [7:0] p;
          p = (de_lines % 8 == 0 || de_lines == 767) ? gpix(de_in_line - 1, de_lines) : 8'd0;
          g_seen++;
          if ({hdmi_d[35:28], hdmi_d[23:16], hdmi_d[11:4]} !== {p, p ^ 8'h55, 8'(p << 1)}) g_bad++;
        end
      end else if (hdmi_d != 36'd0) bad_line++;
    end
  end

  // ---- the I2C bus: what is sent, a byte at a time (nothing answers: the lines are only watched)
  logic [7:0] i2c_bytes [$];
  int         i2c_starts = 0, i2c_stops = 0, i2c_n = 0;
  logic [8:0] i2c_sr;
  bit         scl_q = 1, sda_q = 1, i2c_on = 0;
  always @(posedge clk) begin
    scl_q <= scl_t; sda_q <= sda_t;
    if (scl_t && scl_q && sda_q && !sda_t) begin i2c_starts++; i2c_on = 1; i2c_n = 0; end
    else if (scl_t && scl_q && !sda_q && sda_t) begin i2c_stops++; i2c_on = 0; end
    else if (i2c_on && !scl_q && scl_t) begin
      i2c_sr = {i2c_sr[7:0], sda_t}; i2c_n++;
      if (i2c_n == 9) begin i2c_bytes.push_back(i2c_sr[8:1]); i2c_n = 0; if (!i2c_sr[0]) errors++; end   // (the ninth is left for the acknowledge)
    end
  end

  logic [63:0] q;
  string       f;
  initial begin
    repeat (20) @(posedge clk);
    rst <= 0;
    repeat (20) @(posedge clk);
    text(0, 0, 8'h0f, "legend64 on the VC707: lowRISC's text display, 128 columns by 32 rows");
    text(1, 0, 8'h0a, "0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ abcdefghijklmnopqrstuvwxyz !\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~");
    for (int i = 0; i < 16; i++) text(3, i * 8, 8'(i), " colour ");
    for (int i = 0; i < 8; i++) text(4, i * 8, 8'((i << 4) | 15), " ground ");
    for (int r = 0; r < 32; r++) begin cell_wr(r, 0, 16'h0f30 + 16'(r % 10)); cell_wr(r, 127, 16'h0e23); end
    text(31, 100, 8'h1f, "the last row, to the edge >");
    bus(1, 12'h802, 8'h01, 64'd20, q);          // the cursor: column 20
    bus(1, 12'h803, 8'h01, 64'd6, q);           //             row 6
    text(6, 10, 8'h07, "cursor -->");
    // read back: a doubleword of text, a byte of the font (row 8 of 'A' is 0x24: a read gives the first byte of the doubleword), which is changed and put back
    bus(0, 12'd0, 8'h00, 64'h0, q);  check("text doubleword 0", q, 64'h0f65_0f67_0f65_0f30);
    bus(0, 12'hc00 + 12'h041 * 2 + 12'd1, 8'h00, 64'h0, q); check("font byte", q[7:0], 8'h24);
    bus(1, 12'hc00 + 12'h041 * 2 + 12'd1, 8'h01, 64'h5a, q);
    bus(0, 12'hc00 + 12'h041 * 2 + 12'd1, 8'h00, 64'h0, q); check("font byte written", q[7:0], 8'h5a);
    bus(1, 12'hc00 + 12'h041 * 2 + 12'd1, 8'h01, 64'h24, q);
    bus(1, 12'h820 + 12'd1, 8'h07, 64'h0000c0, q);   // palette 1: a lighter blue
    if ($value$plusargs("ppm=%s", f)) begin ppm = $fopen(f, "w"); $fwrite(ppm, "P3\n1024 768\n255\n"); end
    want_frame = 1;
    wait (done);
    if (ppm != 0) $fclose(ppm);
    check("clocks in a frame", frame_clk, 1328 * 806);
    check("lines in a frame", lines, 806);
    check("lines of picture", de_lines, 768);
    check("pixels of picture", n_de, 1024 * 768);
    check("lines of the wrong length, or colour outside the picture", bad_line, 0);
    check("clocks of horizontal sync", hs_clk, 136 * 806);
    check("clocks of vertical sync", vs_clk, 6 * 1328);
    check("clocks from the horizontal sync's start to the picture", first_de_col - 1, 136 + 144);
    $display("@@ video: frame %0d clocks (%0d lines), picture %0d x %0d, 70.07 Hz at 75 MHz", frame_clk, lines, n_de / de_lines, de_lines);
    // ---- graphics: every eighth line of the frame buffer and all of the first and the last (the others are
    // nought, colour 0), read back in part, and a frame of it at the pins
    for (int n = 0; n < 256; n++) bus(1, 12'h900 + 12'(n), 8'h07, {40'h0, 8'(n), 8'(n) ^ 8'h55, 8'(n << 1)}, q);
    for (int y = 0; y < 768; y++) if (y % 8 == 0 || y == 767)
      for (int xw = 0; xw < 128; xw++) begin
        logic [63:0] d;
        for (int i = 0; i < 8; i++) d[8 * i +: 8] = gpix(8 * xw + i, y);
        fbus(1, 17'(y * 128 + xw), 8'hff, d, q);
      end
    fbus(1, 17'(8 * 128 + 5), 8'h04, 64'h0000_0000_00a5_0000, q);       // one byte: (42, 8)
    fbus(0, 17'(8 * 128 + 5), 8'h00, 64'h0, q);
    begin
      logic [63:0] d;
      for (int i = 0; i < 8; i++) d[8 * i +: 8] = i == 2 ? 8'ha5 : gpix(40 + i, 8);
      check("frame buffer doubleword after a byte written", q, d);
    end
    fbus(1, 17'(8 * 128 + 5), 8'h04, {40'h0, gpix(42, 8), 16'h0}, q);
    fbus(0, 17'(767 * 128 + 127), 8'h00, 64'h0, q); check("the frame buffer's last byte", q[63:56], gpix(1023, 767));
    bus(1, 12'h800, 8'h01, 64'h1, q);            // graphics
    done = 0; gcheck = 1; first_de_col = -1;
    if ($value$plusargs("gppm=%s", f)) begin ppm = $fopen(f, "w"); $fwrite(ppm, "P3\n1024 768\n255\n"); end else ppm = 0;
    wait (done);
    gcheck = 0;
    if (ppm != 0) $fclose(ppm);
    check("graphics: clocks in a frame", frame_clk, 1328 * 806);
    check("graphics: pixels of picture", n_de, 1024 * 768);
    check("graphics: clocks from the horizontal sync's start to the picture", first_de_col - 1, 136 + 144);
    check("graphics: pixels compared", g_seen, 1024 * 768);
    check("graphics: pixels of the wrong colour", g_bad, 0);
    bus(1, 12'h800, 8'h01, 64'h0, q);            // text again
    if (!$test$plusargs("noi2c")) begin
      wait (i2c_stops == 17);
      check("I2C messages", i2c_starts, 17);
      check("I2C bytes", i2c_bytes.size(), 2 + 16 * 3);
      check("I2C switch address", i2c_bytes[0], 8'he8);
      check("I2C switch channel", i2c_bytes[1], 8'h20);
      check("ADV7511 address", i2c_bytes[2], 8'h72);
      check("ADV7511 power register", i2c_bytes[3], 8'h41);
      check("ADV7511 power up", i2c_bytes[4], 8'h10);
      check("ADV7511 last register", i2c_bytes[48], 8'hd6);
      check("ADV7511 last value", i2c_bytes[49], 8'hc0);
    end
    $display("@@ video: %s (%0d errors)", errors == 0 ? "PASS" : "FAIL", errors);
    $finish;
  end
endmodule
