// See LICENSE for license details.
// Simulation of the HDMI test card (hdmi_test_top.sv) with stand-ins for the FPGA's clock and pad cells: a frame
// is measured at the pins as the ADV7511 would take it -- its length, its lines, the syncs, the picture's place
// -- and written to +ppm=<file>, which check_frame.py compares with the card pixel by pixel.
//   make sim-hdmi-test        (+bars: the centre button held, +solid: the west button)
`timescale 1ns / 1ps
module IBUFDS (input wire I, IB, output wire O); assign O = I; endmodule
module BUFG (input wire I, output wire O); assign O = I; endmodule
module IOBUF (inout wire IO, input wire I, T, output wire O); assign O = 1'b0; endmodule
module ODDR #(parameter DDR_CLK_EDGE = "SAME_EDGE") (output reg Q, input wire C, CE, D1, D2, R, S);
  always @(posedge C) Q <= D1;
  always @(negedge C) Q <= D2;
endmodule
// (the pixel clock itself: 148.5 MHz, locked a little after the reset has gone)
module MMCME2_BASE #(parameter real CLKIN1_PERIOD = 5.0, parameter integer DIVCLK_DIVIDE = 1,
                     parameter real CLKFBOUT_MULT_F = 5.0, parameter real CLKOUT0_DIVIDE_F = 1.0) (
    input wire CLKIN1, CLKFBIN, PWRDWN, RST,
    output wire CLKFBOUT, CLKFBOUTB, CLKOUT0B, CLKOUT1, CLKOUT1B, CLKOUT2, CLKOUT2B, CLKOUT3, CLKOUT3B, CLKOUT4, CLKOUT5, CLKOUT6,
    output reg CLKOUT0 = 0, output reg LOCKED = 0);
  localparam real HALF = CLKIN1_PERIOD * DIVCLK_DIVIDE * CLKOUT0_DIVIDE_F / CLKFBOUT_MULT_F / 2.0;
  always #(HALF) CLKOUT0 = ~CLKOUT0;
  int n = 0;
  always @(posedge CLKIN1) if (RST) begin n <= 0; LOCKED <= 0; end else if (n < 50) n <= n + 1; else LOCKED <= 1;
  assign CLKFBOUT = CLKIN1;
endmodule

module tb #(parameter CARD_MEM = "card.mem", parameter PAL_MEM = "palette.mem", parameter DET_MEM = "detail.mem");
  logic clk = 0, rst = 1;
  always #2.5 clk = ~clk;        // 200 MHz
  wire [35:0] hdmi_d;
  wire        hdmi_de, hdmi_hsync, hdmi_vsync, hdmi_clk;
  wire [7:0]  led;
  bit         bars, solid;
  initial begin bars = $test$plusargs("bars"); solid = $test$plusargs("solid"); end
  hdmi_test_top #(.CARD_MEM(CARD_MEM), .PAL_MEM(PAL_MEM), .DET_MEM(DET_MEM)) dut (
      .sys_clk_p(clk), .sys_clk_n(~clk), .sys_rst(rst), .GPIO_SW({solid, bars}), .LED(led),
      .HDMI_D(hdmi_d), .HDMI_CLK(hdmi_clk), .HDMI_DE(hdmi_de), .HDMI_HSYNC(hdmi_hsync), .HDMI_VSYNC(hdmi_vsync),
      .HDMI_SPDIF(), .IIC_SCL_MAIN(), .IIC_SDA_MAIN(), .IIC_MUX_RESET_B());

  int errors = 0;
  task automatic check(input string what, input longint got, input longint want);
    if (got !== want) begin errors++; $display("@@ hdmi-test: %s is %0d, should be %0d", what, got, want); end
  endtask
  longint frame_clk = 0, n_de = 0, hs_clk = 0, vs_clk = 0;
  int     de_lines = 0, de_in_line = 0, first_de_line = -1, first_de_col = -1, col = 0, lines = 0, bad_line = 0, ppm = 0;
  bit     measuring = 0, done = 0, vs_q = 0, hs_q = 0;
  realtime t_frame;
  always @(posedge hdmi_clk) begin
    vs_q <= hdmi_vsync; hs_q <= hdmi_hsync;
    if (!vs_q && hdmi_vsync) begin                // the vertical sync begins: a frame from here to here
      if (measuring) begin done = 1; measuring = 0; t_frame = $realtime - t_frame; end
      else if (!done) begin measuring = 1; t_frame = $realtime; end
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
        if (hdmi_d[27:24] != hdmi_d[35:32] || hdmi_d[15:12] != hdmi_d[23:20] || hdmi_d[3:0] != hdmi_d[11:8]) bad_line++;
      end else if (hdmi_d != 36'd0) bad_line++;
    end
  end
  string f;
  initial begin
    if ($value$plusargs("ppm=%s", f)) begin ppm = $fopen(f, "w"); $fwrite(ppm, "P3\n1920 1080\n255\n"); end
    repeat (20) @(posedge clk);
    rst <= 0;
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
    check("LED 0 (locked)", led[0], 1);
    $display("@@ hdmi-test: frame %0d clocks (%0d lines) in %.3f ms: %.3f Hz; picture %0d x %0d", frame_clk, lines, t_frame / 1e6, 1e9 / t_frame, n_de / de_lines, de_lines);
    $display("@@ hdmi-test: timing %s (%0d errors)", errors == 0 ? "PASS" : "FAIL", errors);
    $finish;
  end
endmodule
