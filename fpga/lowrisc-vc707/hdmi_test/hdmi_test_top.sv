// See LICENSE for license details.
//
// hdmi_test_top: a test card on the VC707's HDMI connector and nothing else -- no processor, no memory
// controller, no software -- for finding out whether a fault is in the display's path (the pixel clock, the
// ADV7511 and its set-up, the board's lines, the cable, the monitor) or in the system that normally draws on
// it. It builds in a few minutes (make hdmi-test) and is loaded by JTAG like any other bitstream.
//
// The picture is 1920 x 1080 at 60 Hz (CEA-861: 2200 x 1125 in all, both syncs high when active) on a pixel
// clock of 148.5 MHz from an MMCM on the board's 200 MHz clock: the same clock, the same timing and the same
// transmitter module (src/hdmi_adv7511.sv, with its I2C set-up) as the system's display has.
//   * The card is a fixed block memory, 480 x 270 bytes (mkcard.py: card.mem), each byte shown as 4 x 4 pixels
//     in one of 256 fixed colours (palette.mem). mkcard.py says what is on it.
//   * What needs single pixels is shown over it: a white line one pixel wide on the frame's four edges (a
//     monitor that shows all four has all 1920 x 1080 where they should be), and along the bottom a panel of
//     1024 x 128 single pixels from a second block memory (mkcard.py: detail.mem) -- text in letters of 8 x 12
//     pixels, and stripes, lines, chequers and dots of one pixel beside the same of two and three. Sharp and
//     even when every pixel is shown as sent; blurred, banded or shimmering when the picture is scaled or
//     pixels are taken on the wrong clock edge.
//   * While the centre push-button (GPIO_SW[0]) is held, the block memory is left out of it -- eight colour
//     bars from the counters alone, with the same edge lines -- to tell a wrong picture from a wrong memory.
//   * While the west push-button (GPIO_SW[1]) is held, the picture is one colour, changing every second (white,
//     red, green, blue, black), for looking at one colour's lines at a time.
//   (Push-buttons, not the DIP switches: those stay as the system wants them, and with nothing held the card
//   is shown.)
// LED 0: the MMCM is locked.  LED 1: the pixel clock runs (about a second on, a second off).
// LED 2: frames are made (turns over every 32).  LED 3: the 200 MHz clock runs.
// LED 4: the I2C set-up is being sent (about once in 1.3 s).  LEDs 7:5: the two buttons and the reset button.
`default_nettype none
module hdmi_test_top #(
    parameter CARD_MEM = "card.mem",
    parameter PAL_MEM  = "palette.mem",
    parameter DET_MEM  = "detail.mem"
) (
    input  wire        sys_clk_p, sys_clk_n,      // 200 MHz
    input  wire        sys_rst,                   // the CPU RESET button (high when pressed)
    input  wire [1:0]  GPIO_SW,                   // push-buttons, high when pressed: centre, west
    output wire [7:0]  LED,
    output wire [35:0] HDMI_D,
    output wire        HDMI_CLK,
    output wire        HDMI_DE,
    output wire        HDMI_HSYNC,
    output wire        HDMI_VSYNC,
    output wire        HDMI_SPDIF,
    inout  wire        IIC_SCL_MAIN,
    inout  wire        IIC_SDA_MAIN,
    output wire        IIC_MUX_RESET_B
);
  // ---- the clocks: 200 MHz / 10 * 37.125 / 5 = 148.5 MHz (as g_pix in chip_top.sv)
  wire clk200_i, clk200, pix_u, pix_fb, pix_locked, pclk;
  IBUFDS u_ibuf_clk (.I(sys_clk_p), .IB(sys_clk_n), .O(clk200_i));
  BUFG   u_bufg_ref (.I(clk200_i), .O(clk200));
  MMCME2_BASE #(
      .CLKIN1_PERIOD(5.000), .DIVCLK_DIVIDE(10), .CLKFBOUT_MULT_F(37.125), .CLKOUT0_DIVIDE_F(5.000)
  ) u_mmcm_pix (
      .CLKIN1(clk200), .CLKFBIN(pix_fb), .CLKFBOUT(pix_fb), .CLKFBOUTB(),
      .CLKOUT0(pix_u), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
      .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
      .LOCKED(pix_locked), .PWRDWN(1'b0), .RST(sys_rst)
  );
  BUFG u_bufg_pix (.I(pix_u), .O(pclk));
  (* ASYNC_REG = "TRUE" *) reg [3:0] rst_sync = 4'hf;
  always @(posedge pclk or negedge pix_locked)
    if (!pix_locked) rst_sync <= 4'hf;
    else             rst_sync <= {rst_sync[2:0], 1'b0};
  wire prst = rst_sync[3];
  (* ASYNC_REG = "TRUE" *) reg [1:0] sw0_s, sw1_s;
  always @(posedge pclk) begin sw0_s <= {sw0_s[0], GPIO_SW[0]}; sw1_s <= {sw1_s[0], GPIO_SW[1]}; end
  wire bars_only = sw0_s[1], one_colour = sw1_s[1];

  // ---- the counters: hc 0 to 2199 (the picture 0 to 1919), vc 0 to 1124 (the picture 0 to 1079)
  localparam int H_ACT = 1920, H_FP = 88, H_SYN = 44, H_ALL = 2200;
  localparam int V_ACT = 1080, V_FP = 4,  V_SYN = 5,  V_ALL = 1125;
  reg [11:0] hc, vc;
  reg [16:0] rowbase;                 // the card's byte for the first pixel of this line
  reg [5:0]  frames;
  wire       h_last = hc == H_ALL - 1, v_last = vc == V_ALL - 1;
  always @(posedge pclk)
    if (prst) begin hc <= 0; vc <= 0; rowbase <= 0; frames <= 0; end
    else begin
      hc <= h_last ? 12'd0 : hc + 12'd1;
      if (h_last) begin
        vc <= v_last ? 12'd0 : vc + 12'd1;
        if (v_last) begin rowbase <= 0; frames <= frames + 6'd1; end
        else if (vc < V_ACT && vc[1:0] == 2'd3) rowbase <= rowbase + 17'd480;      // four lines to a row of the card
      end
    end

  // ---- the card, and a pixel's way out: the counters, the card's address, two clocks for the block memory,
  // one for the colour, one for what the logic draws over it
  (* rom_style = "block" *) reg [7:0] card [0:129599];
  reg [23:0] pal [0:255];
  (* rom_style = "block" *) reg [7:0] detail [0:16383];      // the panel: 128 rows of 1024 bits, eight to a byte
  initial begin $readmemh(CARD_MEM, card); $readmemh(PAL_MEM, pal); $readmemh(DET_MEM, detail); end
  localparam int DX = 448, DY = 944, DW = 1024, DH = 128;
  typedef struct packed {
    logic        de, hs, vs;
    logic        edge_px;             // on the frame's edge
    logic        patch;               // in the panel of single pixels
    logic [2:0]  bar;                 // which of the eight bars
  } px_t;
  px_t       p0, p1, p2, p3, p4;
  reg [16:0] addr;
  reg [7:0]  q, q2;
  reg [16:0] daddr;
  reg [7:0]  dq, dq2;
  reg [2:0]  dsel1, dsel2;
  reg        dq3;
  wire [11:0] dxr = hc - 12'(DX), dyr = vc - 12'(DY);
  reg [23:0] col, rgb;
  reg        de, hs, vs;
  reg [27:0] beat;                    // a second of pixel clocks
  reg [2:0]  which;                   // the colour of the one-colour picture, a second each
  wire       second = beat == 28'd148_499_999;
  wire [23:0] solid = which == 3'd0 ? 24'hffffff : which == 3'd1 ? 24'hff0000 : which == 3'd2 ? 24'h00ff00 :
                      which == 3'd3 ? 24'h0000ff : 24'h000000;
  wire       in_patch = hc >= DX && hc < DX + DW && vc >= DY && vc < DY + DH;
  function automatic [23:0] bar_colour(input [2:0] b);         // white, yellow, cyan, green, magenta, red, blue, black
    return {{8{!b[1]}}, {8{!b[2]}}, {8{!b[0]}}};
  endfunction
  always @(posedge pclk) begin
    beat <= second ? 28'd0 : beat + 28'd1;
    if (second) which <= which == 3'd4 ? 3'd0 : which + 3'd1;
    p0.de <= hc < H_ACT && vc < V_ACT;
    p0.hs <= hc >= H_ACT + H_FP && hc < H_ACT + H_FP + H_SYN;
    p0.vs <= vc >= V_ACT + V_FP && vc < V_ACT + V_FP + V_SYN;
    p0.edge_px <= hc == 0 || hc == H_ACT - 1 || vc == 0 || vc == V_ACT - 1;
    p0.patch <= in_patch;
    daddr <= {dyr[6:0], dxr[9:0]};
    p0.bar <= 3'(hc / 240);
    addr <= rowbase + {8'd0, hc[10:2]};
    p1 <= p0; q  <= card[addr]; dq  <= detail[daddr[16:3]]; dsel1 <= daddr[2:0];
    p2 <= p1; q2 <= q;          dq2 <= dq;                  dsel2 <= dsel1;
    p3 <= p2; col <= pal[q2];   dq3 <= dq2[dsel2];
    p4 <= p3;
    rgb <= !p3.de ? 24'h0 : p3.edge_px ? 24'hffffff : one_colour ? solid : bars_only ? bar_colour(p3.bar) :
           p3.patch ? {24{dq3}} : col;
    de <= p3.de; hs <= p3.hs; vs <= p3.vs;
    if (prst) begin de <= 1'b0; hs <= 1'b0; vs <= 1'b0; beat <= 28'd0; which <= 3'd0; end
  end

  // ---- the ADV7511 and its set-up, as the system has them
  wire scl_t, sda_t, sda_i;
  hdmi_adv7511 #(.CLK_HZ(148_500_000)) u_hdmi (
      .clk(pclk), .rst(prst), .vid_r(rgb[23:16]), .vid_g(rgb[15:8]), .vid_b(rgb[7:0]),
      .vid_hsync(hs), .vid_vsync(vs), .vid_de(de),
      .hdmi_d(HDMI_D), .hdmi_de(HDMI_DE), .hdmi_hsync(HDMI_HSYNC), .hdmi_vsync(HDMI_VSYNC), .hdmi_clk(HDMI_CLK),
      .scl_t(scl_t), .sda_t(sda_t), .sda_i(sda_i));
  IOBUF u_iobuf_scl (.IO(IIC_SCL_MAIN), .I(1'b0), .T(scl_t), .O());
  IOBUF u_iobuf_sda (.IO(IIC_SDA_MAIN), .I(1'b0), .T(sda_t), .O(sda_i));
  assign IIC_MUX_RESET_B = 1'b1;
  assign HDMI_SPDIF = 1'b0;

  // ---- the LEDs
  reg [27:0] beat200;
  always @(posedge clk200) beat200 <= beat200 + 28'd1;
  reg [22:0] i2c_seen;                // the clock line low keeps the LED on for a twentieth of a second
  always @(posedge pclk) if (!scl_t) i2c_seen <= '1; else if (i2c_seen != 0) i2c_seen <= i2c_seen - 23'd1;
  assign LED = {sys_rst, GPIO_SW[1], GPIO_SW[0], i2c_seen != 0, beat200[27], frames[5], which[0], pix_locked};
endmodule
`default_nettype wire
