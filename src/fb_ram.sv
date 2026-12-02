// See LICENSE for license details.
// fb_ram: the frame buffer's memory, WORDS doublewords of eight pixels, on one clock. The picture's side reads
// (the data two clocks after the address); the processor's side writes bytes and reads (likewise two clocks).
// The memory is made of pieces of 4096 doublewords, each with its own output register, so that what is between
// the block memories and the next flip-flop is only the choice of a piece.
`default_nettype none
module fb_ram #(
    parameter int unsigned WORDS = 98304
) (
    input  wire                      clk,
    input  wire  [$clog2(WORDS)-1:0] addra,
    output reg   [63:0]              douta,
    input  wire                      enb,
    input  wire  [7:0]               web,
    input  wire  [$clog2(WORDS)-1:0] addrb,
    input  wire  [63:0]              dinb,
    output reg   [63:0]              doutb
);
  localparam int unsigned AW = $clog2(WORDS);
  localparam int unsigned N  = (WORDS + 4095) / 4096;
  wire [63:0] qa [N], qb [N];
  reg  [AW-13:0] sela, selb;
  for (genvar g = 0; g < N; g++) begin : g_piece
    (* ram_style = "block" *) reg [63:0] mem [0:4095];
    reg [63:0] ra, rb;
    wire       hit = enb && addrb[AW-1:12] == g;
    always @(posedge clk) begin
      ra <= mem[addra[11:0]];
      if (hit) begin
        for (int i = 0; i < 8; i++) if (web[i]) mem[addrb[11:0]][i*8 +: 8] <= dinb[i*8 +: 8];
        rb <= mem[addrb[11:0]];
      end
    end
    assign qa[g] = ra;
    assign qb[g] = rb;
  end
`ifndef SYNTHESIS
  // (for a test bench to look at: the whole memory in one piece)
  reg [63:0] shadow [0:WORDS-1];
  always @(posedge clk)
    if (enb && addrb < WORDS)
      for (int i = 0; i < 8; i++) if (web[i]) shadow[addrb][i*8 +: 8] <= dinb[i*8 +: 8];
`endif
  always @(posedge clk) begin
    sela  <= addra[AW-1:12];
    selb  <= addrb[AW-1:12];
    douta <= sela < N ? qa[sela] : 64'h0;
    doutb <= selb < N ? qb[selb] : 64'h0;
  end
endmodule
`default_nettype wire
