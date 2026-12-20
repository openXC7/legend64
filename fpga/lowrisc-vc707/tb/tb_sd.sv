// See LICENSE for license details.
// Simulation of the VC707's SD slot with lowRISC's SD host: legend64_soc and sd_periph joined as the top level
// joins them (the register port at 0x4000_8000 beside the memory controller's, PLIC source 4), a behavioural
// line memory in place of the DDR3 controller, legend64's SD card model on the card's lines (each line the
// host's while it drives, else the card's, else pulled up). From legend64's fpga/tb/tb_sd.sv.
// The monitor is legend64's with this board's SD driver (sw/lowrisc_sd.h, -DSD_WRITE_TEST): see tb/build.sh.
//
// After the prompt 'c' is typed (registers, interrupt, initialisation, the SCR on one data line, block 0 and
// then blocks 0..7 on four, then 40 blocks by DMA into main memory: the checksums are compared with the
// card's), then 'C' (block 100 written from the buffer and 200..203 by DMA, read back, and compared here with
// what the card now holds); there must be no CRC error or unknown
// command at the card.   +nosd: the slot is empty, and 'c' must say so and send the card nothing.
//   +sdimg=<file> the card's contents (else block b is filled with sd_fill(b, i), block 0 ending 55 aa);
//   +sdout=<file> writes them out at the end; +sdlog: the card model's log.
`timescale 1ns / 1ps
module ODDR #(parameter DDR_CLK_EDGE = "SAME_EDGE") (output reg Q, input wire C, CE, D1, D2, R, S);   // (the HDMI clock's)
  always @(posedge C) Q <= D1;
  always @(negedge C) Q <= D2;
endmodule

module tb #(
    parameter bit DUAL_ISSUE = 1'b0,  // -GDUAL_ISSUE=1: the dual-issue core
    parameter bit LATE_ALU   = 1'b1,
    parameter bit LINKED_MEM = 1'b1,
    parameter int unsigned SD_BLOCKS = 32768,
    parameter bit          SD_CMD23  = 1'b1     // the card says it has CMD23 (0: multiple-block transfers end with CMD12)
);
  localparam real BIT = 1e9 / 3_000_000;
  logic clk = 0, mac_clk = 0, rst = 1;
  always #10 clk = ~clk;        // 50 MHz
  always #4 mac_clk = ~mac_clk; // 125 MHz
  // the display's pixel clock, 148.5 MHz, and its reset
  logic pclk = 0, prst = 1;
  always #3.367 pclk = ~pclk;
  always @(posedge pclk) prst <= rst;
  // the SD side's clock: 8/3 of the system clock, as the board's 200 MHz is of 75, a little off so that the
  // two slide past each other (+sdsame: the system clock itself)
  logic clk_sd_free = 0;
  bit   sd_same;
  initial sd_same = $test$plusargs("sdsame");
  always #3.74 clk_sd_free = ~clk_sd_free;
  wire  clk_sd = sd_same ? clk : clk_sd_free;
  logic         mem_req, mem_we, mem_ack = 0;
  logic [23:0]  mem_addr;
  logic [511:0] mem_wdata, mem_rdata;
  logic [7:0]   led;
  logic         uart_tx, uart_rx = 1;
  longint cycles = 0, max_cycles = 400_000_000, reads = 0, writes = 0;

  // ---------------------------------------------------------------- the system, as in legend64_vc707.sv
  wire         soc_dcsr_req, dcsr_we;
  wire [21:0]  dcsr_addr_w;                     // 16 MiB of register port: the first 64 KiB as before,
  wire [13:0]  dcsr_addr = dcsr_addr_w[13:0];   // the frame buffer in the second half (0x4080_0000)
  wire         dcsr_low  = dcsr_addr_w[21:14] == 8'd0;
  wire         fb_sel    = dcsr_addr_w[21];
  // (the frame buffer's memory: a model of the controller's native port, which the display has to itself here --
  // the processor's memory in this test bench is not behind that port)
  wire         v_cmd_valid, v_cmd_we, v_cmd_ready, v_wd_valid, v_wd_ready, v_rd_valid;
  wire [23:0]  v_cmd_addr;
  wire [511:0] v_wd_data, v_rd_data;
  wire [63:0]  v_wd_we;
  ddr_native_model fbmem (
      .clk, .rst, .cmd_valid(v_cmd_valid), .cmd_we(v_cmd_we), .cmd_addr(v_cmd_addr), .cmd_ready(v_cmd_ready),
      .wd_valid(v_wd_valid), .wd_data(v_wd_data), .wd_we(v_wd_we), .wd_ready(v_wd_ready), .rd_valid(v_rd_valid), .rd_data(v_rd_data));
  wire [31:0]  dcsr_wdata;
  wire [7:0]   dcsr_be;
  wire [63:0]  dcsr_wdata64, sd_q, sd_x_wdata, sd_x_rdata;
  wire         sd_ack, sd_irq, sd_x_req, sd_x_we, sd_x_gnt, sd_x_rvalid;
  wire [29:0]  sd_x_addr;
  wire [7:0]   sd_x_be;
  // (the text display, as the top level has it: the monitor shows on it what it sends to the UART)
  wire         vid_sel  = fb_sel || (dcsr_low && (dcsr_addr[13:12] == 2'b01 || dcsr_addr[13:11] == 3'b111));
  wire         sd_sel   = dcsr_low && dcsr_addr[13] && !vid_sel;
  wire         dcsr_req = soc_dcsr_req && !sd_sel && !vid_sel;
  wire [63:0]  vid_q;
  wire         vid_ack;
  wire         wide_sel = sd_sel || vid_sel;
  wire [63:0]  wide_q   = vid_sel ? vid_q : sd_q;
  video_periph #(.PIX_HZ(148_500_000)) u_video (
      .clk, .rst, .pclk(pclk), .prst(prst), .req(soc_dcsr_req && vid_sel), .we(dcsr_we),
      .addr({dcsr_addr[13], dcsr_addr[13] ? dcsr_addr[10] : dcsr_addr[11], dcsr_addr[10:1]}), .fb(fb_sel), .fb_addr({1'b0, dcsr_addr_w[20:1]}),
      .be(dcsr_be), .wdata(dcsr_wdata64), .ack(vid_ack), .rdata(vid_q),
      .m_cmd_valid(v_cmd_valid), .m_cmd_we(v_cmd_we), .m_cmd_addr(v_cmd_addr), .m_cmd_ready(v_cmd_ready),
      .m_wd_valid(v_wd_valid), .m_wd_data(v_wd_data), .m_wd_we(v_wd_we), .m_wd_ready(v_wd_ready),
      .m_rd_valid(v_rd_valid), .m_rd_data(v_rd_data),
      .hdmi_d(), .hdmi_de(), .hdmi_hsync(), .hdmi_vsync(), .hdmi_clk(), .scl_t(), .sda_t(), .sda_i(1'b1));
  // the screen's text: the rows that are not empty are printed at the end (+screen), and the monitor's prompt
  // must be on it
  function automatic string screen_row(input int r);
    string t = "";
    for (int c = 0; c < 128; c++) t = {t, string'(u_video.the_fstore.text[r * 32 + c / 4][16 * (c % 4) +: 8])};
    for (int c = 127; c >= 0 && t[c] == " "; c--) t = t.substr(0, c - 1);
    return t;
  endfunction
  function automatic bit screen_ok(input bit show);
    bit ok = 0; string t;
    for (int r = 0; r < 45; r++) begin
      t = screen_row(r);
      if (show && t.len() != 0) $display("@@ screen %2d: %s", r, t);
      if (t == ">") ok = 1;                    // (the monitor's prompt)
    end
    return ok;
  endfunction
  wire         dcsr_ack = dcsr_req;              // (no memory controller registers here)
  wire         s_clk, s_cmd_o, s_cmd_oe, s_dat_oe, c_cmd_o, c_cmd_oe;
  wire [3:0]   s_dat_o, c_dat_o, c_dat_oe, s_dat;
  wire         s_cmd = s_cmd_oe ? s_cmd_o : c_cmd_oe ? c_cmd_o : 1'b1;
  for (genvar gi = 0; gi < 4; gi++) begin : g_sdat
    assign s_dat[gi] = s_dat_oe ? s_dat_o[gi] : c_dat_oe[gi] ? c_dat_o[gi] : 1'b1;
  end
  bit          s_cd_n = 0;

  wire         s_clk_o, s_clk_oe;
  assign       s_clk = s_clk_oe ? s_clk_o : 1'b1;
  sd_periph #(.SD_NUM(8), .SD_DEN(3), .FAST_N(8'd3), .BASE_MHZ(8'd25), .CAP_DLY(2'd2)) u_sd (
      .clk, .rst, .clk_sd,
      .req(soc_dcsr_req && sd_sel), .we(dcsr_we), .addr(dcsr_addr[12:1]), .be(dcsr_be), .wdata(dcsr_wdata64),
      .ack(sd_ack), .rdata(sd_q), .irq(sd_irq), .to_led(),
      .x_req(sd_x_req), .x_we(sd_x_we), .x_addr(sd_x_addr), .x_wdata(sd_x_wdata), .x_be(sd_x_be),
      .x_gnt(sd_x_gnt), .x_rvalid(sd_x_rvalid), .x_rdata(sd_x_rdata),
      .sd_clk_o(s_clk_o), .sd_clk_oe(s_clk_oe), .sd_cmd_o(s_cmd_o), .sd_cmd_oe(s_cmd_oe), .sd_cmd_i(s_cmd),
      .sd_dat_o(s_dat_o), .sd_dat_oe(s_dat_oe), .sd_dat_i(s_dat), .sd_detect(s_cd_n));

  legend64_soc #(.DCSR_AW(24), .CLK_HZ(50_000_000), .BAUD(3_000_000), .BUILD_ID(32'h51a0_0005),
                .DUAL_ISSUE(DUAL_ISSUE), .LATE_ALU(LATE_ALU), .LINKED_MEM(LINKED_MEM), .BOOT_HEX(`BOOT_HEX)) dut (
      .clk, .rst, .ddr_ready(1'b1), .ddr_soft(1'b0), .clk_meas_hz(32'd0),
      .dcsr_req(soc_dcsr_req), .dcsr_we, .dcsr_addr(dcsr_addr_w), .dcsr_wdata,
      .dcsr_ack(dcsr_ack || sd_ack || vid_ack), .dcsr_rdata(wide_sel ? wide_q[31:0] : 32'h0),
      .dcsr_be, .dcsr_wdata64, .dcsr_wide(wide_sel), .dcsr_rdata_hi(wide_q[63:32]),
      .ext_irq(1'b0), .ext_irq2(sd_irq),
      .x_req(sd_x_req), .x_we(sd_x_we), .x_addr(sd_x_addr), .x_wdata(sd_x_wdata), .x_be(sd_x_be),
      .x_gnt(sd_x_gnt), .x_rvalid(sd_x_rvalid), .x_rdata(sd_x_rdata),
      .mem_req, .mem_we, .mem_addr, .mem_wdata, .mem_ack, .mem_rdata,
      .uart_tx, .uart_rx, .led, .dip(8'h00), .btn(5'h0),
      .mac_clk, .mac_rst(rst), .mac_tx_clk(mac_clk), .mac_tx_rst(rst), .tx_pcs_frames(16'h0),
      .rx_tdata(8'h00), .rx_tvalid(1'b0), .rx_tlast(1'b0), .rx_tuser(1'b0),
      .tx_tdata(), .tx_tvalid(), .tx_tlast(), .tx_tready(1'b1), .pcs_status(16'h0c03),
      .fl_addr(), .fl_dq_i(16'hffff), .fl_dq_o(), .fl_dq_t(), .fl_ce_n(), .fl_oe_n(), .fl_we_n(), .fl_adv_n(), .reconfig()
  );

  // ---------------------------------------------------------------- memory
  logic [511:0] lines[int];
  int delay = 0;
  logic mem_req_seen = 0;
  always @(posedge clk) begin
    cycles <= cycles + 1;
    if (mem_req != mem_req_seen) begin   // two-phase: a change of mem_req is a request
      delay <= delay + 1;
      if (delay == 6) begin
        if (mem_we) begin lines[int'(mem_addr)] = mem_wdata; writes <= writes + 1; end
        else begin mem_rdata <= lines.exists(int'(mem_addr)) ? lines[int'(mem_addr)] : {16{32'hdeadbeef}}; reads <= reads + 1; end
        mem_ack <= !mem_ack; mem_req_seen <= mem_req;   // ...and a change of mem_ack the answer
      end
    end else begin
      delay <= 0;
    end
    if (cycles > max_cycles) begin $display("\n@@ timeout"); $finish; end
  end

  // ---------------------------------------------------------------- the SD card
  bit        sd_nocard = 0, sd_rep_ok = 0, sd_wr_ok = 0, sd_sum_seen = 0, sdhci_ok = 0;
  int        e_mem = 0, sd_both = 0;              // clocks in which host and card both drove a line
  always @(posedge s_clk) if ((s_cmd_oe && c_cmd_oe) || (s_dat_oe && c_dat_oe != 0)) sd_both++;
  sd_model #(.BLOCKS(SD_BLOCKS), .CMD23(SD_CMD23)) sd (.clk(s_clk), .cmd_i(s_cmd), .cmd_o(c_cmd_o), .cmd_oe(c_cmd_oe),
                                                      .dat_i(s_dat), .dat_o(c_dat_o), .dat_oe(c_dat_oe));
  function automatic logic [7:0] sd_fill(input int b, input int i); return 8'((i * 5 + b * 29 + 1) ^ (i >> 2)); endfunction
  function automatic logic [7:0] sd_pat(input int b, input int i); return 8'((i * 7 + b * 13 + 5) ^ (i >> 3)); endfunction
  string sdfile;
  initial begin
    s_cd_n = $test$plusargs("nosd");
    #1;
    if ($value$plusargs("sdimg=%s", sdfile)) $display("@@ sd: %0d bytes of %s", sd.load(sdfile), sdfile);
    else begin
      for (int b = 0; b < 1024; b++) for (int i = 0; i < 512; i++) sd.mem[b * 512 + i] = sd_fill(b, i);
      sd.mem[510] = 8'h55; sd.mem[511] = 8'haa;
    end
  end
  bit sd_sum8_seen = 0, sd_sum40_seen = 0;
  function automatic logic [31:0] sd_sum40();
    logic [31:0] x = 0;
    for (int i = 0; i < 40 * 512; i++) x = x * 31 + 32'(sd.mem[i]);
    return x;
  endfunction
  function automatic logic [31:0] sd_sum8();
    logic [31:0] x = 0;
    for (int i = 0; i < 4096; i++) x = x * 31 + 32'(sd.mem[i]);
    return x;
  endfunction
  function automatic logic [31:0] sd_sum0();
    logic [31:0] x = 0;
    for (int i = 0; i < 512; i++) x = x * 31 + 32'(sd.mem[i]);
    return x;
  endfunction

  // ---------------------------------------------------------------- console
  int    prompts = 0;
  string payload_line = "";           // +sdboot: what the program started from the card says
  bit    linux_end = 0;               // +sdlinux: Linux's init has said its last, or the kernel has given up
  function automatic bit has(input string s, input string w);
    for (int i = 0; i + w.len() <= s.len(); i++) if (s.substr(i, i + w.len() - 1) == w) return 1;
    return 0;
  endfunction
  string line = "";
  always @(posedge clk) if (dut.u_uart.wr_thr) $write("%c", dut.u_uart.wdata);
  always @(posedge clk) if (dut.u_uart.wr_thr && dut.u_uart.wdata != 8'h0d) begin
    automatic logic [7:0] ch = dut.u_uart.wdata;
    if (ch == 8'h0a) begin if (has(line, "sdhci-init: done") || has(line, "Kernel panic")) linux_end = 1; line = ""; end else line = {line, string'(ch)};
    if (line == "  SD host registers and buffer: OK, interrupt OK, a card is in the slot") sd_rep_ok = 1;
    if (line == $sformatf("  SD block 0: checksum %08x, signature 55aa", sd_sum0())) sd_sum_seen = 1;
    if (line == "  SD write test: OK") sd_wr_ok = 1;
    if (line.len() > 60 && line.substr(0, 7) == "  SDHCI:" && line.substr(line.len() - 4, line.len() - 1) == ": OK") sdhci_ok = 1;
    if (line == $sformatf("  SD blocks 0..7 in one transfer: checksum %08x", sd_sum8())) sd_sum8_seen = 1;
    if (line == $sformatf("  SD blocks 0..39 by DMA: checksum %08x, memory round them untouched, as the buffer read them", sd_sum40())) sd_sum40_seen = 1;
    if (line == "  SD host registers and buffer: OK, interrupt OK, no card in the slot") sd_nocard = 1;
    if (line == "> ") prompts++;
    if (line.len() > 8 && line.substr(0, 7) == "payload:") payload_line = line;
  end
  task automatic send(input logic [7:0] c);
    uart_rx = 0; #(BIT);
    for (int i = 0; i < 8; i++) begin uart_rx = c[i]; #(BIT); end
    uart_rx = 1; #(BIT);
  endtask

  initial begin
    void'($value$plusargs("max_cycles=%d", max_cycles));
    repeat (20) @(posedge clk);
    rst <= 0;
    wait (prompts == 1);
    if ($test$plusargs("sdlinux")) begin        // +sdlinux: 's' with Linux on the card (mkfatimg.py --kernel= --init=): run until its init is done
      #(20 * BIT) send("s");
      wait (linux_end);
      #(4000 * BIT);
      $display("");
      $display("@@ sdlinux: card: %0d commands, %0d with a bad CRC, %0d unknown, %0d out of range, %0d data blocks with a bad CRC, %0d blocks read, %0d written, %0d CMD12, %0d CMD23; lines driven by both for %0d clocks; cycles=%0d",
               sd.n_cmd, sd.n_cmd_crc, sd.n_unknown, sd.n_range, sd.n_dat_crc, sd.n_rd_blocks, sd.n_wr_blocks, sd.n_stop, sd.n_cmd23, sd_both, cycles);
      if ($value$plusargs("sdout=%s", sdfile)) sd.save(sdfile);
      $finish;
    end
    if ($test$plusargs("sdboot")) begin         // +sdboot: 's' -- the system on the card (+sdimg=<an image from tb/mkfatimg.py>) is started
      #(20 * BIT) send("s");
      wait (payload_line.len() > 60);
      #(400 * BIT);
      $display("");
      $display("@@ sdboot: %s", payload_line);
      $display("@@ sd card: %0d commands, %0d with a bad CRC, %0d unknown, %0d blocks read, %0d written; lines driven by both for %0d clocks", sd.n_cmd, sd.n_cmd_crc, sd.n_unknown, sd.n_rd_blocks, sd.n_wr_blocks, sd_both);
      $finish;
    end
    #(20 * BIT) send("c");
    wait (prompts == 2);
    if (s_cd_n) begin        // (+nosd: the monitor is to say so and leave the lines alone)
      $display("\n@@ sdtest (no card): %s (%0d commands reached the slot)", (sd_nocard && sd.n_cmd == 0 && !sd.rx_on) ? "PASS" : "FAIL", sd.n_cmd);
      $finish;
    end else begin
    $display("\n@@ sd: after 'c': %0d commands, %0d blocks read (%0d data blocks on four lines, %0d on one), %0d written",
             sd.n_cmd, sd.n_rd_blocks, sd.n_wide_rd, sd.n_narrow_rd, sd.n_wr_blocks);
    sd_rep_ok = sd_rep_ok && sd_sum_seen && sd_sum8_seen && sd_sum40_seen && sd.n_wr_blocks == 0 && sd.n_wr_cmds == 0 && sd.n_narrow_rd == 1;
    sd_sum_seen = 0;
    #(20 * BIT) send("C");
    wait (prompts == 3);
    for (int i = 0; i < 512; i++) if (sd.mem[100 * 512 + i] !== sd_pat(100, i)) e_mem++;
    for (int b = 200; b < 204; b++) for (int i = 0; i < 512; i++) if (sd.mem[b * 512 + i] !== sd_pat(b, i)) e_mem++;
    for (int i = 0; i < 512; i++) if (sd.mem[300 * 512 + i] !== sd_pat(300, i)) e_mem++;       // (the standard registers' own block)
    for (int b = 400; b < 412; b++) for (int i = 0; i < 512; i++) if (sd.mem[b * 512 + i] !== sd_pat(b, i)) e_mem++;
    for (int b = 399; b < 413; b += 13) for (int i = 0; i < 512; i++) if (sd.mem[b * 512 + i] !== sd_fill(b, i)) e_mem++;
    for (int b = 299; b < 302; b += 2) for (int i = 0; i < 512; i++) if (sd.mem[b * 512 + i] !== sd_fill(b, i)) e_mem++;
    for (int b = 99; b < 205; b += (b == 99 ? 2 : b == 101 ? 98 : b == 199 ? 5 : 1))     // the neighbours: 99, 101, 199, 204
      for (int i = 0; i < 512; i++) if (sd.mem[b * 512 + i] !== sd_fill(b, i)) e_mem++;
    $display("\n@@ sdtest: %s (report %s, write test %s, standard registers %s, %0d bytes of the card differ from what was written; card: %0d commands, %0d with a bad CRC, %0d unknown, %0d out of range, %0d data blocks with a bad CRC, %0d blocks read, %0d written, %0d CMD12; lines driven by both for %0d clocks; cache coherence checked by the monitor)",
             (sd_rep_ok && sd_wr_ok && sdhci_ok && sd_sum_seen && e_mem == 0 && sd.n_cmd_crc == 0 && sd.n_unknown == 0 && sd.n_range == 0 && sd.n_dat_crc == 0
              && sd.n_wr_blocks == 18 && sd_both == 0) ? "PASS" : "FAIL",
             sd_rep_ok ? "OK" : "FAILED", sd_wr_ok ? "OK" : "FAILED", sdhci_ok ? "OK" : "FAILED", e_mem, sd.n_cmd, sd.n_cmd_crc, sd.n_unknown, sd.n_range, sd.n_dat_crc,
             sd.n_rd_blocks, sd.n_wr_blocks, sd.n_stop, sd_both);
    #(20 * BIT) send("v");                // the graphics: the monitor's own test of the frame buffer, and its picture
    wait (prompts == 4);
    begin
      bit fb_ok = 0; int e_fb = 0;
      for (int r = 0; r < 45; r++) if (screen_row(r) == "  frame buffer: OK") fb_ok = 1;
      repeat (40000) @(posedge clk);       // (what was drawn last is in the memory within half a millisecond)
      for (int y = 0; y < 1080; y += 13) for (int x = 0; x < 1920; x += 5) begin
        logic [23:0] want, got;
        want = (y == 0 || y == 1079 || x == 0 || x == 1919) ? 24'hffffff : {8'(x >> 3), 8'(y >> 3), 8'((x + y) >> 4)};
        got  = fbmem.top[(y * 1920 + x) / 16][32 * ((y * 1920 + x) % 16) +: 24];
        if (got !== want) e_fb++;
      end
      if (fbmem.errors != 0) e_fb += fbmem.errors;
      $display("@@ graphics: %s (the monitor's test %s, %0d pixels of its picture wrong)", (fb_ok && e_fb == 0) ? "OK" : "FAILED", fb_ok ? "OK" : "FAILED", e_fb);
    end
    $display("@@ screen: %s", screen_ok($test$plusargs("screen")) ? "OK (the monitor's prompt is on it)" : "FAILED");
    if ($value$plusargs("sdout=%s", sdfile)) sd.save(sdfile);
    $display("@@ done: cycles=%0d line reads=%0d line writes=%0d", cycles, reads, writes);
    $finish;
    end
  end
endmodule

// (the clock buffer in lowRISC's sd_clock_divider)
module BUFG (input wire I, output wire O);
  assign O = I;
endmodule
