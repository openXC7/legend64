// See LICENSE for license details.
// fb_ram: the frame buffer's memory, WORDS doublewords of eight pixels, on two clocks. The picture's side (clka)
// reads, the data four clocks after the address; the processor's side (clkb) writes bytes and reads, the data
// two clocks after. The memory is made of pieces of 4096 doublewords. On the picture's side, whose clock is the
// fast one, each piece has its own output register behind the block memories', and the choice of a piece is made
// in two steps of eight, so that no step is more than a block memory's output or one choice of eight.
`default_nettype none
module fb_ram #(
    parameter int unsigned WORDS = 259200
) (
    input  wire                      clka,
    input  wire  [$clog2(WORDS)-1:0] addra,
    output reg   [63:0]              douta,
    input  wire                      clkb,
    input  wire                      enb,
    input  wire  [7:0]               web,
    input  wire  [$clog2(WORDS)-1:0] addrb,
    input  wire  [63:0]              dinb,
    output reg   [63:0]              doutb
);
  localparam int unsigned AW = $clog2(WORDS);
  localparam int unsigned N  = (WORDS + 4095) / 4096;
  localparam int unsigned NG = (N + 7) / 8;
  wire [63:0] qa [NG * 8], qb [N];
  reg  [AW-13:0] sela1, sela2, sela3, selb;
  for (genvar g = 0; g < NG * 8; g++) begin : g_piece
    if (g < N) begin : g_mem
      (* ram_style = "block" *) reg [63:0] mem [0:4095];
      reg [63:0] ra, ra2, rb;
      wire       hit = enb && addrb[AW-1:12] == g;
      always @(posedge clka) begin
        ra  <= mem[addra[11:0]];
        ra2 <= ra;
      end
      always @(posedge clkb)
        if (hit) begin
          for (int i = 0; i < 8; i++) if (web[i]) mem[addrb[11:0]][i*8 +: 8] <= dinb[i*8 +: 8];
          rb <= mem[addrb[11:0]];
        end
      assign qa[g] = ra2;
      assign qb[g] = rb;
    end else begin : g_none
      assign qa[g] = 64'h0;
    end
  end
`ifndef SYNTHESIS
  // (for a test bench to look at: the whole memory in one piece)
  reg [63:0] shadow [0:WORDS-1];
  always @(posedge clkb)
    if (enb && addrb < WORDS)
      for (int i = 0; i < 8; i++) if (web[i]) shadow[addrb][i*8 +: 8] <= dinb[i*8 +: 8];
`endif
  reg [63:0] m1 [NG];
  always @(posedge clka) begin
    sela1 <= addra[AW-1:12];
    sela2 <= sela1;
    sela3 <= sela2;
    for (int k = 0; k < NG; k++) m1[k] <= qa[{k[AW-16:0], sela2[2:0]}];
    douta <= (sela3 >> 3) < NG ? m1[sela3[AW-13:3]] : 64'h0;
  end
  always @(posedge clkb) begin
    selb  <= addrb[AW-1:12];
    doutb <= selb < N ? qb[selb] : 64'h0;
  end
endmodule
`default_nettype wire
