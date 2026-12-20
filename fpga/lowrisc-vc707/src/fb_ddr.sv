// See LICENSE for license details.
// fb_ddr: the display's graphics kept in the main memory (DDR3) and not in block memories: 1920 x 1080 pixels
// of 32 bits (a doubleword holds two; in each, blue is the low byte, then green, then red, and the top byte is
// not used: the frame buffer Linux calls XRGB8888), 7.9 MiB in the last 8 MiB of the memory, which the
// processor's own memory must then leave alone (the device tree gives Linux 8 MiB less).
// The memory is the controller's native port (LiteDRAM: 512 bits to a command, a "line" of 64 bytes or 16
// pixels), shared with the processor's cache by ddr_share.sv.
//
// The picture. A scan line is 120 lines of the memory. They are read ahead into a buffer of four scan lines
// (eight block memories) on the system clock, as fast as the controller takes the commands, and the picture is
// made from the buffer on the pixel clock: a scan line is fetched as soon as there is room for it, which is
// from two scan lines before it is shown, so it is in the buffer a whole scan line early, however the
// processor's own reads fall in between. The first lines of a frame are fetched in the frame's flyback. The
// pixel side says when a scan line begins and when a frame has ended by turning a flip-flop over; a scan line
// that begins before it is all there is counted (the last doublewords of the range read the counts).
//
// Scrolling. The screen's first scan line need not be the memory's first: doubleword 4 of the last memory line
// (written like the frame buffer, not kept in the memory) holds the scan line of the memory shown at the top
// (bits 10:0) and the number of scan lines the picture goes round in (bits 26:16; 0 leaves it as it is; H after
// reset; 1092 at most fit), so scan line y of the screen is line (first + y) mod round of the memory. A new
// value is used from the next frame's beginning, so a frame is all of one or of the other. To scroll the text
// up a row is then to write one number and to clear the row that has come round, not to copy the screen.
//
// Two pictures. Bit 20 of `addr' is the second buffer's: as much again, in the 8 MiB of the memory below the
// first's (which must then be kept from the processor too). Bit 31 of doubleword 4 says which is shown, the
// scan lines above being its; like them it counts from the next frame's beginning, and bit 30 reads as the
// one that is shown now: draw in the other, turn bit 31 over, and wait for bit 30 to follow.
//
// For finding faults. Doubleword 5 sets how the memory is used: bits 3:0 the reads allowed on their way at once
// (8 after reset; 0 leaves it), bit 4 `apart' and bits 11:8 `gap' for ddr_share (reads and writes kept from
// each other: see there). Doubleword 6 reads a sum over all the lines fetched for the last whole frame (low
// half) and the number of frames whose sum was not the one before's (high half): with a still picture that
// number stands unless the memory gave the display something else.
//
// The processor's side, on the register port (a doubleword `addr` of the frame buffer, byte enables; `done`
// when it is written or `rdata` stands). The frame buffer is not behind the processor's cache, so what it
// writes has to reach the memory by this way, and a memory line at a time, not a doubleword:
//   * written bytes are gathered in NW lines kept here, each with a mark for every byte written. A line is sent
//     to the memory -- only its marked bytes: the controller has byte enables -- when its place is wanted for
//     another, when the processor reads it, and in any case within half a millisecond. Nothing is read from
//     the memory in order to write.
//   * a read is from one more line kept here, fetched from the memory when it is not the one wanted; bytes
//     written since are put into it as well, so a read always sees the last write.
// So a fill or a copy of the screen costs one write, and a copy one read as well, for every 64 bytes.
`default_nettype none
module fb_ddr #(
    parameter [23:0]       BASE_LINE = 24'hFE0000,   // the frame buffer's first line of the memory
    parameter int unsigned W  = 1920,
    parameter int unsigned H  = 1080,
    parameter int unsigned NW = 4                    // lines being written
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         en,          // an access begins: addr, be and wdata stand until done
    input  wire  [7:0]  be,          // 0: a read
    input  wire  [20:0] addr,
    input  wire  [63:0] wdata,
    output reg   [63:0] rdata,
    output reg          done,
    // or a whole line at once (the GPU): `wide', line addr[20:3], written with the enables wbe (0: a read, then on rline)
    input  wire         wide,
    input  wire  [63:0] wbe,
    input  wire  [511:0] wline,
    output wire  [511:0] rline,
    input  wire         gfx_on,      // the graphics are shown: the picture is fetched
    output wire  [7:0]  cfg,         // for ddr_share: bit 4 apart, 3:0 gap
    // the controller's native port (through ddr_share)
    output wire         cmd_valid, cmd_we,
    output wire  [23:0] cmd_addr,
    input  wire         cmd_ready,
    output wire         wd_valid,
    output wire  [511:0] wd_data,
    output wire  [63:0] wd_we,
    input  wire         wd_ready,
    input  wire         rd_valid,
    input  wire  [511:0] rd_data,
    // the pixel side: the pixel wanted (column g_x of scan line g_y), its colour six clocks after
    input  wire         pclk,
    input  wire  [10:0] g_x, g_y,
    input  wire         g_line_tgl,  // turns over as a scan line of the picture begins
    input  wire         g_frame_tgl, // turns over when the picture's last scan line has been shown
    output reg   [23:0] g_rgb
);
  localparam int unsigned LPL = W * 4 / 64;          // memory lines to a scan line: 120
  localparam int unsigned IW  = $clog2(NW);

  // ================================================================ the processor's side
  wire [17:0] b_line   = addr[20:3];           // (the buffer, and the line of it)
  wire [2:0]  b_off    = addr[2:0];
  wire        b_status = &addr[19:3] && !addr[20];
  wire        b_wr     = wide ? wbe != 64'h0 : be != 8'h00;
  assign      rline    = r_data;
  reg         pend;
  reg  [NW-1:0] w_valid;
  reg  [17:0]   w_tag  [NW];
  reg  [63:0]   w_mask [NW];
  reg  [511:0]  w_data [NW];
  reg           r_valid;
  reg  [17:0]   r_tag;
  reg           show_r, show_l;                // the buffer to be shown; as taken
  reg  [511:0]  r_data;
  reg  [IW-1:0] victim, fl_i;
  reg           fl_cmd_done, fl_wd_done;
  reg  [NW-1:0] sweep;               // lines to be sent because their half millisecond is up
  reg  [14:0]   timer;
  reg  [31:0]   n_under, n_flush, n_fetch;
  reg  [10:0]   yoff_r, vh_r, yoff_l, mem_y;   // the first scan line and the round; the first as taken; the one being fetched
  reg  [16:0]   yoff120;                       // the first's first line of the memory
  reg  [3:0]    c_max, c_gap;
  reg           c_apart, sum_ok;
  reg  [31:0]   sum, sum_last, n_chg;
  assign cfg = {3'd0, c_apart, c_gap};
  typedef enum logic [1:0] {S_IDLE, S_FLUSH, S_RCMD, S_RWAIT} st_e;
  st_e st;

  logic [NW-1:0] w_hit;
  logic [IW-1:0] hit_i, free_i, sweep_i;
  logic          any_free;
  always_comb begin
    hit_i = '0; free_i = '0; sweep_i = '0; any_free = 1'b0;
    for (int i = NW - 1; i >= 0; i--) begin
      w_hit[i] = w_valid[i] && w_tag[i] == b_line;
      if (w_hit[i]) hit_i = IW'(i);
      if (!w_valid[i]) begin free_i = IW'(i); any_free = 1'b1; end
      if (sweep[i] && w_valid[i]) sweep_i = IW'(i);
    end
  end
  wire        any_hit = |w_hit;
  wire        r_hit   = r_valid && r_tag == b_line;
  wire [63:0] be_line = wide ? wbe : {56'd0, be} << {b_off, 3'b000};
  wire [511:0] wd_line = wide ? wline : {8{wdata}};

  // ================================================================ the picture's side (system clock)
  (* ASYNC_REG = "TRUE" *) reg [2:0] lt_s, ft_s;
  wire        line_ev  = lt_s[2] ^ lt_s[1], frame_ev = ft_s[2] ^ ft_s[1];
  reg  [10:0] shown, fill_y;         // scan lines begun this frame; the scan line being fetched
  reg  [16:0] sc_line;               // its next line of the memory
  reg  [6:0]  sc_req, sc_got;
  reg  [3:0]  sc_out;                // reads on their way
  reg         armed, restart;
  wire        b_reading = st == S_RCMD || st == S_RWAIT;     // the processor's read: the picture's wait
  wire        sc_room   = fill_y < H && fill_y < shown + 11'd3;
  wire        sc_want   = armed && !restart && sc_room && sc_req != LPL && sc_out < c_max && !b_reading;
  wire        br_cmd    = (st == S_FLUSH && !fl_cmd_done) || (st == S_RCMD && sc_out == 0);
  assign cmd_valid = br_cmd || sc_want;
  assign cmd_we    = st == S_FLUSH && !fl_cmd_done;
  // (a written line's command once gone, the picture's reads go on while its data is waited for: the address is theirs again)
  wire [17:0] c_line = cmd_we ? w_tag[fl_i] : st == S_RCMD ? b_line : {show_l, sc_line};
  assign cmd_addr  = {BASE_LINE[23:18], BASE_LINE[17] ^ c_line[17], c_line[16:0]};
  assign wd_valid  = st == S_FLUSH && !fl_wd_done;
  assign wd_data   = w_data[fl_i];
  assign wd_we     = w_mask[fl_i];
  wire        sc_fire = sc_want && !br_cmd && cmd_ready;
  wire        sc_resp = rd_valid && st != S_RWAIT;
  logic [31:0] fold;
  always_comb begin fold = '0; for (int i = 0; i < 16; i++) fold ^= rd_data[32 * i +: 32]; end
  // the buffer: four scan lines of 120 memory lines
  (* ram_style = "block" *) reg [511:0] lb [0:511];
  always @(posedge clk) if (sc_resp) lb[{fill_y[1:0], sc_got}] <= rd_data;

  always @(posedge clk) begin
    lt_s <= {lt_s[1:0], g_line_tgl}; ft_s <= {ft_s[1:0], g_frame_tgl};
    done <= 1'b0;
    if (rst) begin
      pend <= 1'b0; w_valid <= '0; r_valid <= 1'b0; victim <= '0; st <= S_IDLE; sweep <= '0; timer <= '0;
      shown <= 0; fill_y <= 0; sc_line <= 0; sc_req <= 0; sc_got <= 0; sc_out <= 0; armed <= 1'b0; restart <= 1'b0;
      n_under <= 0; n_flush <= 0; n_fetch <= 0;
      show_r <= 1'b0; show_l <= 1'b0; yoff_r <= 0; vh_r <= 11'(H); yoff_l <= 0; yoff120 <= 0; mem_y <= 0;
      c_max <= 4'd8; c_gap <= 0; c_apart <= 1'b0; sum <= 0; sum_last <= 0; n_chg <= 0; sum_ok <= 1'b0;
    end else begin
      // ---- the picture
      sc_out <= sc_out + {3'd0, sc_fire} - {3'd0, sc_resp};
      yoff_l <= yoff_r; yoff120 <= 17'(yoff_r * 7'd120);
      if (sc_fire) begin
        sc_line <= sc_line + 17'd1; sc_req <= sc_req + 7'd1;
        if (sc_req == LPL - 1) begin
          if (mem_y == vh_r - 11'd1) begin mem_y <= 0; sc_line <= 0; end
          else mem_y <= mem_y + 11'd1;
        end
      end
      if (sc_resp) begin
        sum <= {sum[30:0], sum[31]} ^ fold;
        sc_got <= sc_got + 7'd1;
        if (sc_got == LPL - 1) begin sc_got <= 0; sc_req <= 0; fill_y <= fill_y + 11'd1; n_fetch <= n_fetch + 1; end
      end
      if (line_ev) begin
        if (armed && !restart && fill_y <= shown) n_under <= n_under + 1;
        shown <= shown + 11'd1;
      end
      if (frame_ev) restart <= 1'b1;
      if (restart && sc_out == 0 && !sc_resp && !sc_fire) begin
        restart <= 1'b0; armed <= gfx_on;
        if (armed && fill_y == H) begin sum_last <= sum; sum_ok <= 1'b1; if (sum_ok && sum != sum_last) n_chg <= n_chg + 1; end
        else sum_ok <= 1'b0;
        sum <= 0; show_l <= show_r;
        shown <= 0; fill_y <= 0; sc_line <= yoff120; mem_y <= yoff_l; sc_req <= 0; sc_got <= 0;
      end
      // ---- the processor's accesses, and the lines sent in between
      timer <= timer + 15'd1;
      if (&timer) sweep <= w_valid;
      if (en) pend <= 1'b1;
      unique case (st)
        S_IDLE:
          if (pend) begin
            if (b_status) begin
              rdata <= b_off == 3'd0 ? {32'd0, n_under} : b_off == 3'd1 ? {32'd0, n_fetch} : b_off == 3'd2 ? {32'd0, n_flush} :
                       b_off == 3'd3 ? {42'd0, fill_y, shown} : b_off == 3'd4 ? {32'd0, show_r, show_l, 3'd0, vh_r, 5'd0, yoff_r} :
                       b_off == 3'd5 ? {52'd0, c_gap, 3'd0, c_apart, c_max} : b_off == 3'd6 ? {n_chg, sum_last} : 64'h4642_4444_0000_0020;
              if (be != 8'h00 && b_off == 3'd5) begin
                if (wdata[3:0] != 0) c_max <= wdata[3] ? 4'd8 : wdata[3:0];
                c_apart <= wdata[4]; c_gap <= wdata[11:8];
              end
              if (be != 8'h00 && b_off == 3'd4) begin
                yoff_r <= wdata[10:0]; show_r <= wdata[31];
                if (wdata[26:16] != 0) vh_r <= wdata[26:16];
              end
              done <= 1'b1; pend <= 1'b0;
            end else if (b_wr) begin
              if (any_hit || any_free) begin
                automatic logic [IW-1:0] i = any_hit ? hit_i : free_i;
                for (int k = 0; k < 64; k++) if (be_line[k]) w_data[i][8 * k +: 8] <= wd_line[8 * k +: 8];
                w_mask[i]  <= any_hit ? w_mask[i] | be_line : be_line;
                w_tag[i]   <= b_line;
                w_valid[i] <= 1'b1;
                if (r_hit) for (int k = 0; k < 64; k++) if (be_line[k]) r_data[8 * k +: 8] <= wd_line[8 * k +: 8];
                done <= 1'b1; pend <= 1'b0;
              end else begin
                fl_i <= victim; victim <= victim + 1'b1; fl_cmd_done <= 1'b0; fl_wd_done <= 1'b0; st <= S_FLUSH;
              end
            end else if (any_hit) begin         // a read of a line with bytes still here: they go first
              fl_i <= hit_i; fl_cmd_done <= 1'b0; fl_wd_done <= 1'b0; st <= S_FLUSH;
            end else if (r_hit) begin
              rdata <= r_data[{b_off, 6'b000000} +: 64];
              done <= 1'b1; pend <= 1'b0;
            end else st <= S_RCMD;
          end else if (|(sweep & w_valid)) begin
            fl_i <= sweep_i; sweep[sweep_i] <= 1'b0; fl_cmd_done <= 1'b0; fl_wd_done <= 1'b0; st <= S_FLUSH;
          end
        S_FLUSH: begin
          if (cmd_ready && !fl_cmd_done) fl_cmd_done <= 1'b1;
          if (wd_ready && !fl_wd_done) fl_wd_done <= 1'b1;
          if ((fl_cmd_done || cmd_ready) && (fl_wd_done || wd_ready)) begin
            w_valid[fl_i] <= 1'b0; n_flush <= n_flush + 1; st <= S_IDLE;
          end
        end
        S_RCMD: if (sc_out == 0 && cmd_ready) st <= S_RWAIT;
        S_RWAIT: if (rd_valid) begin r_data <= rd_data; r_tag <= b_line; r_valid <= 1'b1; st <= S_IDLE; end
        default: st <= S_IDLE;
      endcase
    end
  end

  // ================================================================ the pixel side
  // the buffer's line (one clock, and one for the block memories' own register), a quarter of it, a pixel
  // of the quarter, and two clocks more to be where the display expects it
  reg [511:0] q0, q1;
  reg [127:0] q128;
  reg [31:0]  q32;
  reg [23:0]  rgb5;
  reg [3:0]   x1, x2, x3;
  always @(posedge pclk) begin
    q0   <= lb[{g_y[1:0], g_x[10:4]}];  x1 <= g_x[3:0];
    q1   <= q0;                         x2 <= x1;
    q128 <= q1[{x2[3:2], 7'd0} +: 128]; x3 <= x2;
    q32  <= q128[{x3[1:0], 5'd0} +: 32];
    rgb5 <= q32[23:0];
    g_rgb <= rgb5;
  end
endmodule
`default_nettype wire
