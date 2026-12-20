// See LICENSE for license details.
// Simulation of the display on its own (video_periph.sv: fstore2, the frame buffer in the main memory -- fb_ddr.sv
// -- and the ADV7511's side), with the register port driven from here as legend64_soc drives it, and the memory
// controller's native port a model (ddr_native_model.sv) which the display shares (ddr_share.sv) with a stand-in
// for the processor's cache that reads and writes lines of its own all the while and checks what it reads. Text is written and read back, a font byte is changed and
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
  always #6.666 clk = ~clk;      // 75 MHz: the bus
  logic pclk = 0, prst = 1;
  always #3.367 pclk = ~pclk;    // 148.5 MHz: the picture
  always @(posedge pclk) prst <= rst;
  logic        req = 0, we = 0;
  logic [11:0] addr = 0;
  logic        fb = 0;
  logic [20:0] fb_addr = 0;
  logic [7:0]  be = 0;
  logic [63:0] wdata = 0;
  wire         ack;
  wire [63:0]  rdata;
  wire [35:0]  hdmi_d;
  wire         hdmi_de, hdmi_hsync, hdmi_vsync, hdmi_clk, scl_t, sda_t;
  // ---- the memory: the display (b) and the stand-in for the cache (a) on one native port
  wire         b_cmd_valid, b_cmd_we, b_cmd_ready, b_wd_valid, b_wd_ready, b_rd_valid;
  wire [23:0]  b_cmd_addr;
  wire [511:0] b_wd_data, m_wd_data, m_rd_data;
  wire [63:0]  b_wd_we, m_wd_we;
  logic        a_cmd_valid = 0, a_cmd_we = 0, a_wd_valid = 0;
  logic [23:0] a_cmd_addr = 0;
  logic [511:0] a_wd_data = 0;
  wire         a_cmd_ready, a_wd_ready, a_rd_valid;
  wire         m_cmd_valid, m_cmd_we, m_cmd_ready, m_wd_valid, m_wd_ready, m_rd_valid;
  wire [23:0]  m_cmd_addr;
  wire [7:0]   m_cfg;
  ddr_share u_share (
      .clk, .rst, .cfg(m_cfg),
      .a_cmd_valid, .a_cmd_we, .a_cmd_addr, .a_cmd_ready, .a_wd_valid, .a_wd_data, .a_wd_we(64'hffff_ffff_ffff_ffff), .a_wd_ready, .a_rd_valid,
      .b_cmd_valid, .b_cmd_we, .b_cmd_addr, .b_cmd_ready, .b_wd_valid, .b_wd_data, .b_wd_we, .b_wd_ready, .b_rd_valid,
      .m_cmd_valid, .m_cmd_we, .m_cmd_addr, .m_cmd_ready, .m_wd_valid, .m_wd_data, .m_wd_we, .m_wd_ready, .m_rd_valid);
  ddr_native_model ddr (
      .clk, .rst, .cmd_valid(m_cmd_valid), .cmd_we(m_cmd_we), .cmd_addr(m_cmd_addr), .cmd_ready(m_cmd_ready),
      .wd_valid(m_wd_valid), .wd_data(m_wd_data), .wd_we(m_wd_we), .wd_ready(m_wd_ready), .rd_valid(m_rd_valid), .rd_data(m_rd_data));
  // the stand-in for the cache: as its adapter does, a write's command and data are offered together and each
  // held until taken, and a read waits for its answer; lines 0 to 255, each holding its own number and a count
  int          a_reads = 0, a_writes = 0, a_bad = 0, a_wait_max = 0;
  logic [31:0] a_gen [0:255];
  logic [31:0] a_r = 32'h1234_5678;
  logic [8:0]  a_gap = 0;
  logic [15:0] a_t = 0;
  logic [7:0]  a_line = 0;
  enum logic [1:0] {A_GAP, A_WR, A_RCMD, A_RWAIT} a_st = A_GAP;
  initial for (int i = 0; i < 256; i++) begin a_gen[i] = 0; ddr.low[i] = {{15{32'(i)}}, 32'd0}; end
  wire [511:0] a_want = {{15{24'd0, a_line}}, a_gen[a_line]};
  always @(posedge clk) begin
    a_r <= {a_r[30:0], a_r[31] ^ a_r[21] ^ a_r[1] ^ a_r[0]};
    if (rst) begin a_st <= A_GAP; a_cmd_valid <= 0; a_wd_valid <= 0; a_gap <= 9'd20; end
    else case (a_st)
      A_GAP: if (a_gap != 0) a_gap <= a_gap - 9'd1;
             else begin
               a_line <= a_r[7:0]; a_cmd_addr <= {16'd0, a_r[7:0]}; a_cmd_valid <= 1; a_t <= 0;
               if (a_r[9]) begin
                 a_cmd_we <= 1; a_wd_valid <= 1; a_wd_data <= {{15{24'd0, a_r[7:0]}}, a_gen[a_r[7:0]] + 32'd1};
                 a_gen[a_r[7:0]] <= a_gen[a_r[7:0]] + 32'd1; a_st <= A_WR;
               end else begin a_cmd_we <= 0; a_st <= A_RCMD; end
             end
      A_WR: begin
        if (a_cmd_valid && a_cmd_ready) a_cmd_valid <= 0;
        if (a_wd_valid && a_wd_ready) a_wd_valid <= 0;
        if ((!a_cmd_valid || a_cmd_ready) && (!a_wd_valid || a_wd_ready)) begin
          a_cmd_we <= 0; a_writes <= a_writes + 1; a_gap <= a_r[20:16] == 0 ? 9'd400 : {5'd0, a_r[14:11]}; a_st <= A_GAP;
        end
      end
      A_RCMD: begin a_t <= a_t + 16'd1; if (a_cmd_ready) begin a_cmd_valid <= 0; a_st <= A_RWAIT; end end
      A_RWAIT: begin
        a_t <= a_t + 16'd1;
        if (a_rd_valid) begin
          if (m_rd_data !== a_want) a_bad <= a_bad + 1;
          if (int'(a_t) > a_wait_max) a_wait_max <= int'(a_t);
          a_reads <= a_reads + 1; a_gap <= a_r[20:16] == 0 ? 9'd400 : {5'd0, a_r[14:11]}; a_st <= A_GAP;
        end
      end
    endcase
  end

  video_periph #(.PIX_HZ(148_500_000)) dut (
      .clk, .rst, .pclk, .prst, .req, .we, .addr, .fb, .fb_addr, .be, .wdata, .ack, .rdata, .fb_wide, .fb_wbe, .fb_wline, .fb_rline,
      .m_cmd_valid(b_cmd_valid), .m_cmd_we(b_cmd_we), .m_cmd_addr(b_cmd_addr), .m_cmd_ready(b_cmd_ready),
      .m_wd_valid(b_wd_valid), .m_wd_data(b_wd_data), .m_wd_we(b_wd_we), .m_wd_ready(b_wd_ready),
      .m_rd_valid(b_rd_valid), .m_rd_data(m_rd_data), .m_cfg,
      .hdmi_d, .hdmi_de, .hdmi_hsync, .hdmi_vsync, .hdmi_clk, .scl_t, .sda_t, .sda_i(1'b0));

  int errors = 0;
  task automatic bus(input bit w, input [11:0] a, input [7:0] b, input [63:0] d, output [63:0] q);
    @(posedge clk); req <= 1; we <= w; addr <= a; fb <= 0; be <= w ? b : 8'h00; wdata <= d;
    do @(posedge clk); while (!ack);
    q = rdata; req <= 0;
    do @(posedge clk); while (ack);
  endtask
  task automatic fbus(input bit w, input [20:0] a, input [7:0] b, input [63:0] d, output [63:0] q);
    @(posedge clk); req <= 1; we <= w; fb_addr <= a; fb <= 1; be <= w ? b : 8'h00; wdata <= d;
    do @(posedge clk); while (!ack);
    q = rdata; req <= 0;
    do @(posedge clk); while (ack);
  endtask
  // a whole line (the GPU's way): enables 0 a read
  logic fb_wide = 0; logic [63:0] fb_wbe = 0; logic [511:0] fb_wline = 0; wire [511:0] fb_rline;
  task automatic lbus(input bit w, input [17:0] a, input [63:0] b, input [511:0] d, output [511:0] l);
    @(posedge clk); req <= 1; we <= w; fb_addr <= {a, 3'd0}; fb <= 1; be <= 8'h5a; wdata <= '1; fb_wide <= 1; fb_wbe <= b; fb_wline <= d;
    do @(posedge clk); while (!ack);
    l = fb_rline; req <= 0;
    do @(posedge clk); while (ack);
    fb_wide <= 0;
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
  int     de_lines = 0, de_in_line = 0, first_de_line = -1, first_de_col = -1, col = 0, line_len = 0, lines = 0, bad_line = 0, ppm = 0;
  bit     measuring = 0, done = 0, vs_q = 0, hs_q = 0, want_frame = 0, gcheck = 0;
  int     g_bad = 0, g_seen = 0, g_first = 0, g_round = 1080;   // (scrolled: the memory's scan line at the top, and the round)
  logic [23:0] g_spec = 24'hc0ffee, g_xor = 0;        // (g_xor: the second buffer's picture is the first's with this)
  // (graphics: the pixel at (x, y) was written as gpix(x, y), 24 bits of colour)
  function automatic [23:0] gpix(input int x, input int y); return 24'((x * 32'h010305) ^ (y * 32'h0b0701) ^ (x << 13) ^ (y << 3)); endfunction
  function automatic bit gline(input int y); return y % 8 == 0 || y == 1079 || y == 1; endfunction
  always @(posedge hdmi_clk) begin
    vs_q <= hdmi_vsync; hs_q <= hdmi_hsync;
    if (!vs_q && hdmi_vsync) begin                // the vertical sync begins (both syncs are high when active): a frame from here to here
      if (measuring) begin done = 1; measuring = 0; end
      else if (want_frame && !done) begin measuring = 1; frame_clk = 0; n_de = 0; hs_clk = 0; vs_clk = 0; de_lines = 0; lines = 0; col = 0; de_in_line = 0; end
    end
    if (measuring) begin
      frame_clk++;
      if (hdmi_vsync) vs_clk++;
      if (hdmi_hsync) hs_clk++;
      if (!hs_q && hdmi_hsync) begin              // a line from one horizontal sync to the next
        if (lines > 0 && col != 2200) bad_line++;
        if (de_in_line != 0) begin de_lines++; if (de_in_line != 1920) bad_line++; end
        lines++; col = 0; de_in_line = 0;
      end
      col++;
      if (hdmi_de) begin
        if (de_in_line == 0 && first_de_col < 0) begin first_de_col = col; first_de_line = lines; end
        de_in_line++; n_de++;
        if (ppm != 0) $fwrite(ppm, "%0d %0d %0d\n", hdmi_d[35:28], hdmi_d[23:16], hdmi_d[11:4]);
        if (gcheck) begin
          logic [23:0] p;
          int my;
          my = (de_lines + g_first) % g_round;
          p = my < 1080 && gline(my) ? gpix(de_in_line - 1, my) ^ g_xor : 24'd0;
          if (g_xor == 0 && my == 2 && de_in_line - 1 == 5) p = g_spec;
          g_seen++;
          if ({hdmi_d[35:28], hdmi_d[23:16], hdmi_d[11:4]} !== p) begin g_bad++; if (g_bad <= 5) $display("@@ video: pixel (%0d, %0d) is %06x, should be %06x", de_in_line - 1, de_lines, {hdmi_d[35:28], hdmi_d[23:16], hdmi_d[11:4]}, p); end
        end
      end else if (hdmi_d != 36'd0) bad_line++;
    end
  end

  // ---- the I2C bus: what is sent, a byte at a time (nothing answers: the lines are only watched)
  logic [7:0] i2c_bytes [$];
  int         i2c_starts = 0, i2c_stops = 0, i2c_n = 0;
  logic [8:0] i2c_sr;
  bit         scl_q = 1, sda_q = 1, i2c_on = 0;
  always @(posedge pclk) begin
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
    text(0, 0, 8'h0f, "legend64 on the VC707: lowRISC's text display, 120 columns by 45 rows, 1920 x 1080");
    text(1, 0, 8'h0a, "0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ abcdefghijklmnopqrstuvwxyz !\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~");
    for (int i = 0; i < 16; i++) text(3, i * 8, 8'(i), " colour ");
    for (int i = 0; i < 8; i++) text(4, i * 8, 8'((i << 4) | 15), " ground ");
    for (int r = 0; r < 45; r++) begin cell_wr(r, 0, 16'h0f30 + 16'(r % 10)); cell_wr(r, 119, 16'h0e23); end
    text(44, 92, 8'h1f, "the last row, to the edge >");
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
    if ($value$plusargs("ppm=%s", f)) begin ppm = $fopen(f, "w"); $fwrite(ppm, "P3\n1920 1080\n255\n"); end
    want_frame = 1;
    wait (done);
    if (ppm != 0) $fclose(ppm);
    check("clocks in a frame", frame_clk, 2200 * 1125);
    check("lines in a frame", lines, 1125);
    check("lines of picture", de_lines, 1080);
    check("pixels of picture", n_de, 1920 * 1080);
    check("lines of the wrong length, or colour outside the picture", bad_line, 0);
    check("clocks of horizontal sync", hs_clk, 44 * 1125);
    check("clocks of vertical sync", vs_clk, 5 * 2200);
    check("clocks from the horizontal sync's start to the picture", first_de_col - 1, 44 + 148);
    check("lines from the vertical sync's start to the picture", first_de_line, 5 + 36);
    $display("@@ video: frame %0d clocks (%0d lines), picture %0d x %0d, 60 Hz at 148.5 MHz", frame_clk, lines, n_de / de_lines, de_lines);
    // ---- graphics: every eighth scan line of the frame buffer, the second and the last (the others are
    // nought, black), read back in part, and a frame of it at the pins. The frame buffer is in the memory:
    // the model's is cleared first, by the back door.
    for (int i = 0; i < 131072; i++) ddr.top[i] = '0;
    for (int y = 0; y < 1080; y++) if (gline(y))
      for (int xw = 0; xw < 960; xw++) fbus(1, 21'(y * 960 + xw), 8'hff, {8'h00, gpix(2 * xw + 1, y), 8'h00, gpix(2 * xw, y)}, q);
    // bytes and halves: one pixel of an empty scan line a byte at a time, read back whole while its bytes are
    // still on their way to the memory; then a doubleword read from the memory itself, from a line written long ago
    fbus(1, 21'(2 * 960 + 2), 8'h20, 64'h0000_ee00_0000_0000, q);
    fbus(1, 21'(2 * 960 + 2), 8'h40, 64'h00c0_0000_0000_0000, q);
    fbus(1, 21'(2 * 960 + 2), 8'h10, 64'h0000_00ff_0000_0000, q);
    fbus(0, 21'(2 * 960 + 2), 8'h00, 64'h0, q); check("frame buffer doubleword written a byte at a time", q, 64'h00c0_eeff_0000_0000);
    fbus(1, 21'(2 * 960 + 2), 8'h20, 64'h0000_ff00_0000_0000, q);
    fbus(1, 21'(2 * 960 + 2), 8'h10, 64'h0000_00ee_0000_0000, q);
    fbus(0, 21'(2 * 960 + 2), 8'h00, 64'h0, q); check("frame buffer doubleword written over", q, 64'h00c0_ffee_0000_0000);
    fbus(0, 21'(8 * 960 + 5), 8'h00, 64'h0, q); check("frame buffer doubleword from the memory", q, {8'h00, gpix(11, 8), 8'h00, gpix(10, 8)});
    fbus(1, 21'(8 * 960 + 5), 8'h04, 64'h0000_0000_00a5_0000, q);       // one byte: the red of (10, 8)
    fbus(0, 21'(8 * 960 + 5), 8'h00, 64'h0, q);
    check("frame buffer doubleword after a byte written", q, {8'h00, gpix(11, 8), 8'h00, 8'ha5, 16'(gpix(10, 8))});
    fbus(1, 21'(8 * 960 + 5), 8'h04, {40'h0, 8'(gpix(10, 8) >> 16), 16'h0}, q);
    fbus(0, 21'(1079 * 960 + 959), 8'h00, 64'h0, q); check("the frame buffer's last pixel", q[55:32], gpix(1919, 1079));
    // a copy, as a screen is moved: scan line 1 is made from scan line 8 a doubleword at a time, then put back
    for (int xw = 0; xw < 960; xw++) begin fbus(0, 21'(8 * 960 + xw), 8'h00, 64'h0, q); fbus(1, 21'(1 * 960 + xw), 8'hff, q, q); end
    fbus(0, 21'(1 * 960 + 77), 8'h00, 64'h0, q); check("a copied doubleword", q, {8'h00, gpix(155, 8), 8'h00, gpix(154, 8)});
    // the same a line at a time, from scan line 16, with doublewords and bytes in between
    begin logic [511:0] l; int bad = 0;
      for (int k = 0; k < 120; k++) begin lbus(0, 18'(16 * 120 + k), '1, '0, l); lbus(1, 18'(120 + k), '1, l, l); end
      for (int xw = 0; xw < 960; xw++) begin fbus(0, 21'(960 + xw), 8'h00, 64'h0, q); if (q !== {8'h00, gpix(2 * xw + 1, 16), 8'h00, gpix(2 * xw, 16)}) bad++; end
      check("doublewords wrong of a scan line copied by lines", bad, 0);
      fbus(1, 21'(960 + 3), 8'h0f, 64'h1111_1111_2222_2222, q);
      lbus(1, 18'(120), 64'h0000_0000_f000_0001, {16{32'h3333_3333}}, l);
      lbus(0, 18'(120), '0, '0, l);
      check("a line with both kinds of write: doubleword 3", l[255:192], {32'h3333_3333, 32'h2222_2222});
      check("a line with both kinds of write: its first bytes", l[31:0], {8'h00, 16'(gpix(0, 16) >> 8), 8'h33});
      fbus(0, 21'(960 + 3), 8'h00, 64'h0, q); check("the same by the doubleword", q, {32'h3333_3333, 32'h2222_2222});
    end
    for (int xw = 0; xw < 960; xw++) fbus(1, 21'(1 * 960 + xw), 8'hff, {8'h00, gpix(2 * xw + 1, 1), 8'h00, gpix(2 * xw, 1)}, q);
    bus(1, 12'h800, 8'h01, 64'h1, q);            // graphics
    repeat (3) begin done = 0; wait (done); end  // (the first frame after the switch is not yet the picture)
    done = 0; gcheck = 1; first_de_col = -1;
    if ($value$plusargs("gppm=%s", f)) begin ppm = $fopen(f, "w"); $fwrite(ppm, "P3\n1920 1080\n255\n"); end else ppm = 0;
    wait (done);
    gcheck = 0;
    if (ppm != 0) $fclose(ppm);
    check("graphics: clocks in a frame", frame_clk, 2200 * 1125);
    check("graphics: pixels of picture", n_de, 1920 * 1080);
    check("graphics: clocks from the horizontal sync's start to the picture", first_de_col - 1, 44 + 148);
    check("graphics: pixels compared", g_seen, 1920 * 1080);
    check("graphics: pixels of the wrong colour", g_bad, 0);
    // drawn while it is shown: a pixel changed, and seen in a later frame (through the half millisecond)
    fbus(1, 21'(2 * 960 + 2), 8'hf0, 64'h0012_3456_0000_0000, q);
    done = 0; wait (done); done = 0; wait (done);
    fbus(0, 21'(2 * 960 + 2), 8'h00, 64'h0, q); check("a pixel drawn while shown", q, 64'h0012_3456_0000_0000);
    check("the pixel in the memory", ddr.top[2 * 120][191:160], 32'h0012_3456);
    // scrolled: the memory's scan line 1075 at the top, round at 1080; then round at 1088 (the eight more are black)
    g_spec = 24'h123456;
    for (int k = 0; k < 2; k++) begin
      g_first = k ? 1085 : 1075; g_round = k ? 1088 : 1080; g_bad = 0; g_seen = 0;
      fbus(1, 20'hffffc, 8'hff, {37'd0, 11'(k ? 1088 : 0), 5'd0, 11'(g_first)}, q);
      fbus(0, 20'hffffc, 8'h00, 64'h0, q); check("the scroll register", q, {37'd0, 11'(g_round), 5'd0, 11'(g_first)});
      repeat (2) begin done = 0; wait (done); end
      done = 0; gcheck = 1; wait (done); gcheck = 0;
      check("scrolled: pixels compared", g_seen, 1920 * 1080);
      check("scrolled: pixels of the wrong colour", g_bad, 0);
    end
    // the second buffer: drawn while the first is shown, which must not change; then shown from a frame's beginning;
    // and back. (The first is at scan line 0 again, round at 1080.)
    fbus(1, 21'h0ffffc, 8'hff, {37'd0, 11'd1080, 16'd0}, q);
    g_first = 0; g_round = 1080;
    for (int i = 131072; i < 262144; i++) ddr.top[i] = '0;
    repeat (2) begin done = 0; wait (done); end
    g_bad = 0; g_seen = 0; done = 0; gcheck = 1;
    for (int y = 0; y < 1080; y++) if (gline(y)) for (int k = 0; k < 120; k++) begin
      logic [511:0] l;
      for (int x = 0; x < 16; x++) l[32*x+:32] = {8'h00, gpix(16 * k + x, y) ^ 24'h5a5a5a};
      lbus(1, {1'b1, 17'(y * 120 + k)}, '1, l, l);
      if (done) gcheck = 0;
    end
    wait (done); gcheck = 0;
    check("drawing in the hidden buffer: pixels compared", g_seen, 1920 * 1080);
    check("drawing in the hidden buffer: pixels of the wrong colour", g_bad, 0);
    fbus(0, 21'h100000 + 21'(8 * 960 + 5), 8'h00, 64'h0, q); check("a doubleword of the second buffer", q, {8'h00, gpix(11, 8) ^ 24'h5a5a5a, 8'h00, gpix(10, 8) ^ 24'h5a5a5a});
    fbus(0, 21'(8 * 960 + 5), 8'h00, 64'h0, q); check("the same of the first", q, {8'h00, gpix(11, 8), 8'h00, gpix(10, 8)});
    fbus(1, 21'h1ffffc, 8'h0f, 64'h1234_5678, q);        // the second buffer has no registers: this is memory
    fbus(0, 21'h0ffffc, 8'h00, 64'h0, q); check("the scroll register after a write to the second buffer's end", q, {37'd0, 11'd1080, 16'd0});
    for (int k = 0; k < 2; k++) begin                    // over in the middle of a frame: that frame is still the old one
      g_bad = 0; g_seen = 0; done = 0; wait (measuring); wait (de_lines == 500); g_bad = 0; g_seen = 0; gcheck = 1;
      fbus(1, 21'h0ffffc, 8'hff, {32'd0, k == 0, 31'd0}, q);
      fbus(0, 21'h0ffffc, 8'h00, 64'h0, q); check("the buffer asked for, and the one shown", q[31:30], k == 0 ? 2'b10 : 2'b01);
      wait (done); gcheck = 0; check("turned over within a frame: pixels of the wrong colour", g_bad, 0);
      if (g_seen < 1920 * 500) begin errors++; $display("@@ video: only %0d pixels compared", g_seen); end
      fbus(0, 21'h0ffffc, 8'h00, 64'h0, q); check("the buffer shown", q[31:30], k == 0 ? 2'b11 : 2'b00);
      g_xor = k == 0 ? 24'h5a5a5a : 24'h0;
      g_bad = 0; g_seen = 0; done = 0; wait (measuring); gcheck = 1; wait (done); gcheck = 0;
      check("the other buffer: pixels compared", g_seen, 1920 * 1080); check("the other buffer: pixels of the wrong colour", g_bad, 0);
    end
    check("the scroll register is not kept in the memory", ddr.top[131071][319:256], 0);
    // a still picture: the frames' sums do not change; then reads and writes kept apart, fewer reads at once
    begin logic [63:0] s0;
      for (int k = 0; k < 2; k++) begin
        if (k) begin fbus(1, 20'hffffd, 8'hff, 64'h413, q); fbus(0, 20'hffffd, 8'h00, 64'h0, q); check("the memory's settings", q, 64'h413); end
        repeat (2) begin done = 0; wait (done); end
        fbus(0, 20'hffffe, 8'h00, 64'h0, s0);
        // (drawn all the while, each pixel as what it is already: the lines written are sent to the memory
        // between the picture's reads, which must still be of the picture's own lines)
        g_bad = 0; g_seen = 0; done = 0; gcheck = 1;
        for (int xw = 0; !done; xw = (xw + 1) % 960) fbus(1, 21'(8 * 960 + xw), 8'hff, {8'h00, gpix(2 * xw + 1, 8), 8'h00, gpix(2 * xw, 8)}, q);
        gcheck = 0;
        repeat (2) begin done = 0; wait (done); end
        fbus(0, 20'hffffe, 8'h00, 64'h0, q); check("frames whose sum changed, of a still picture", q[63:32] - s0[63:32], 0);
        check("the sum is the same", q[31:0], s0[31:0]);
        check("still: pixels compared", g_seen, 1920 * 1080);
        check("still: pixels of the wrong colour", g_bad, 0);
      end
      $display("@@ video: frame sum %08x, %0d changes counted in all", q[31:0], q[63:32]);
    end
    fbus(0, 20'hffff8, 8'h00, 64'h0, q); check("scan lines begun before they were fetched", q, 0);
    fbus(0, 20'hffff9, 8'h00, 64'h0, q); $display("@@ video: %0d scan lines fetched from the memory", q);
    fbus(0, 20'hffffa, 8'h00, 64'h0, q); $display("@@ video: %0d lines of the memory written by the frame buffer", q);
    check("the memory model's errors", ddr.errors, 0);
    check("wrong lines read by the cache's stand-in", a_bad, 0);
    $display("@@ video: the cache's stand-in: %0d reads (the longest %0d clocks), %0d writes; the memory: %0d reads, %0d writes, at most %0d commands waiting",
             a_reads, a_wait_max, a_writes, ddr.n_rd, ddr.n_wr, ddr.most);
    if (a_reads < 1000 || a_writes < 1000) begin errors++; $display("@@ video: the cache's stand-in did too little"); end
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
