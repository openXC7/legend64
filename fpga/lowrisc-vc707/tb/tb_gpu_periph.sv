// See LICENSE for license details.
// tb_gpu_periph: the GPU itself (gpu_periph.sv with atg_top and its firmware) on the real cache, driven as a processor
// would: through the register port and through main memory, which the processor reaches by the cache's own data port.
// It reads the identification, starts the firmware and the ring, has the GPU fill an area and copy it, and waits for
// the fence, first in memory and then as an interrupt; then everything the GPU wrote is read back through the
// processor's port, with the words on either side. The data port is busy with other addresses meanwhile.
`timescale 1ns/1ps
module tb;
  `include "ghci_regs.vh"
  `include "atg1_regs.vh"
  parameter FW = "";
  localparam int AB = 22;                     // 4 MiB of memory behind a 16 KiB cache
  localparam logic [31:0] B = 32'h8000_0000;
  localparam int RING = 'h5F000, FENCES = 'h5EF00, AREA = 'h40000, COPY = 'h44000, W = 1300;
  logic clk = 0, rst = 1; always #5 clk = !clk;
  int errors = 0;
  logic d_req = 0, d_we, d_gnt, d_rvalid; logic [AB-1:0] d_addr; logic [63:0] d_wdata, d_rdata; logic [7:0] d_be;
  logic x_req, x_we, x_gnt, x_rvalid; logic [29:0] x_addr; logic [63:0] x_wdata, x_rdata; logic [7:0] x_be; logic x_wide; logic [511:0] x_wline, x_rline; logic [63:0] x_wbe;
  logic mem_req, mem_we, mem_ack = 0; logic [AB-7:0] mem_addr; logic [511:0] mem_wdata, mem_rdata;
  logic [511:0] mem [1 << (AB-6)];
  legend_cache #(.LINES_LOG2(8), .ADDR_BITS(AB), .MEM_SYNC(1'b1), .I_WIDE(1'b1), .D_LINK(1'b1)) u_cache (
      .clk, .rst, .i_req(1'b0), .i_addr('0), .i_gnt(), .i_rvalid(), .i_rdata(),
      .d_req, .d_we, .d_addr, .d_wdata, .d_be, .d_gnt, .d_rvalid, .d_rdata,
      .d2_req(1'b0), .d2_we(1'b0), .d2_off('0), .d2_wdata('0), .d2_be('0), .d2_rdata(),
      .e_req(x_req), .e_we(x_we), .e_addr(x_addr[AB-1:0]), .e_wdata(x_wdata), .e_be(x_be), .e_gnt(x_gnt), .e_rvalid(x_rvalid), .e_rdata(x_rdata), .e_wide(x_wide), .e_wline(x_wline), .e_wbe(x_wbe), .e_rline(x_rline),
      .mem_req, .mem_we, .mem_addr, .mem_wdata, .mem_ack, .mem_rdata,
      .stat_rd_count(), .stat_rd_cycles(), .stat_wr_count(), .stat_wr_cycles(), .stat_rd_max(), .stat_wr_max());
  initial forever begin
    @(posedge clk);
    if (!rst && mem_req != mem_ack) begin
      repeat (20) @(posedge clk);
      if (mem_we) mem[mem_addr] = mem_wdata; else mem_rdata <= mem[mem_addr];
      mem_ack <= mem_req;
    end
  end
  logic rq = 0, rwe, rack, irq; logic [14:0] raddr; logic [7:0] rbe; logic [63:0] rwd, rrd;
  gpu_periph #(.IMEM({FW, ".imem.hex"}), .DMEM_B0({FW, ".dmem.b0.hex"}), .DMEM_B1({FW, ".dmem.b1.hex"}), .DMEM_B2({FW, ".dmem.b2.hex"}), .DMEM_B3({FW, ".dmem.b3.hex"})) dut (
      .clk, .rst, .req(rq), .we(rwe), .addr(raddr), .be(rbe), .wdata(rwd), .ack(rack), .rdata(rrd), .irq, .fb_req, .fb_we, .fb_addr, .fb_be, .fb_wdata, .fb_ack, .fb_rdata,
      .sd_x_req(1'b0), .sd_x_we(1'b0), .sd_x_addr('0), .sd_x_wdata('0), .sd_x_be('0), .sd_x_gnt(), .sd_x_rvalid(),
      .x_req, .x_we, .x_addr, .x_wdata, .x_be, .x_gnt, .x_rvalid, .x_wide, .x_wline, .x_wbe, .x_rline);
  // the display's port: 64 KiB of frame buffer
  logic fb_req, fb_we, fb_ack = 0; logic [17:0] fb_addr; logic [63:0] fb_be; logic [511:0] fb_wdata, fb_rdata; logic [63:0] scr [8192]; int fb_n = 0;
  always @(posedge clk) begin
    fb_ack <= fb_req;
    if (fb_req && !fb_ack) begin
      fb_n++; if (fb_addr >= 1024) outside++;
      if (fb_we) for (int b = 0; b < 64; b++) if (fb_be[b]) scr[{fb_addr[9:0], 3'(b >> 3)}][8*(b & 7)+:8] <= fb_wdata[8*b+:8];
      for (int w = 0; w < 8; w++) fb_rdata[64*w+:64] <= scr[{fb_addr[9:0], 3'(w)}];
    end
  end
  int gpu_rd = 0, gpu_wr = 0, outside = 0;
  always @(posedge clk) if (x_req && x_gnt) begin if (x_we) gpu_wr++; else gpu_rd++; if (x_addr >> AB != 0) outside++; end

  semaphore bus = new(1);
  task automatic mw(input int a, input logic [31:0] v);
    bus.get(1); @(negedge clk); d_req = 1; d_we = 1; d_addr = AB'(a); d_be = a[2] ? 8'hf0 : 8'h0f; d_wdata = {v, v};
    forever begin #4; if (d_gnt) break; @(negedge clk); end
    @(negedge clk); d_req = 0; bus.put(1);
  endtask
  task automatic mr(input int a, output logic [31:0] v);
    bus.get(1); @(negedge clk); d_req = 1; d_we = 0; d_addr = AB'(a); d_be = 0;
    forever begin #4; if (d_gnt) break; @(negedge clk); end
    @(negedge clk); d_req = 0; while (1) begin #4; if (d_rvalid) break; @(negedge clk); end
    v = a[2] ? d_rdata[63:32] : d_rdata[31:0]; bus.put(1);
  endtask
  task automatic rw(input logic [16:0] a, input logic [31:0] v);
    @(negedge clk); rq = 1; rwe = 1; raddr = a[16:2]; rbe = a[2] ? 8'hf0 : 8'h0f; rwd = {v, v};
    while (!rack) @(negedge clk); rq = 0; while (rack) @(negedge clk);
  endtask
  task automatic rr(input logic [16:0] a, output logic [31:0] v);
    @(negedge clk); rq = 1; rwe = 0; raddr = a[16:2]; rbe = 0;
    while (!rack) @(negedge clk); v = a[2] ? rrd[63:32] : rrd[31:0]; rq = 0; while (rack) @(negedge clk);
  endtask
  task automatic want(input string n, input logic [16:0] a, input logic [31:0] v, input logic [31:0] m, input int polls);
    logic [31:0] q; int k = 0;
    rr(a, q); while ((q & m) !== (v & m) && k < polls) begin rr(a, q); k++; end
    $display("%0t %s = %h after %0d polls", $time, n, q, k);
    if ((q & m) !== (v & m)) begin errors++; $display("ERROR %s: want %h mask %h", n, v, m); end
  endtask
  bit dead = 0;
  int wp = 0, fence = 0;
  task automatic put(input logic [31:0] v); mw(RING + 4*wp, v); wp = (wp + 1) % 1024; endtask
  // (GHCI 1.0 commands: {flags, dwords, opcode} and what follows)
  task automatic setup();     // page tables; session 1: its addresses 1_0000-4_FFFF are that much into main memory
    put(32'h0618); put(0); put(B + 'h70000); put(0); put('h1000); put(0);                  // MMU_ENABLE
    put(32'h0612); put(1); put(0); put(B + 'h71000); put(0); put('h1000);                  // SESSION_OPEN
    put(32'h0214); put(1);                                                                 // BIND_SESSION
    put(32'h1010); put(1); put(3); put(0); put('h10000); put(0); put(B + 'h10000); put(0); put('h40000); put(0);   // VM_MAP
    put(B + 'h72000); put(0); put('h2000); put(0); put(B + 'h74000); put(0);
  endtask
  task automatic map_screen();  // 8_0000-8_FFFF: the first 64 KiB of the frame buffer
    put(32'h1010); put(1); put(3); put(0); put('h80000); put(0); put(32'h4080_0000); put(0); put('h10000); put(0);
    put(B + 'h76000); put(0); put('h2000); put(0); put(B + 'h78000); put(0);
  endtask
  task automatic fill(input int dst, bytes, input logic [31:0] v); put(32'h0543); put(dst); put(0); put(bytes); put(v); endtask
  task automatic copy(input int src, dst, bytes); put(32'h0840); put(src); put(0); put(dst); put(0); put(bytes); put(0); put(0); endtask
  task automatic go(input string n);
    logic [31:0] q; longint t0; int g0;
    if (dead) return;
    fence++; put(32'h0633); put(B + FENCES); put(0); put(fence); put(0); put(7);      // FENCE: interrupt, memory, and the GPU's own caches written out first
    t0 = $time; g0 = gpu_rd + gpu_wr; rw(GHCI_RING_WPTR, wp);
    for (int k = 0; k < 30000; k++) begin mr(FENCES, q); if (q === fence) break; end
    $display("%0t %s: fence %0d (want %0d) after %0d cycles, %0d requests to the cache", $time, n, q, fence, ($time - t0)/10, gpu_rd + gpu_wr - g0);
    if (q !== fence) begin dead = 1;
      errors++; want("STATUS", GHCI_STATUS, 0, 0, 0); want("FAULT_INFO", GHCI_FAULT_INFO, 0, 0, 0); want("FAULT_ADDR", GHCI_FAULT_ADDR, 0, 0, 0); want("RPTR", GHCI_RING_RPTR, 0, 0, 0);
    end
  endtask
  function automatic logic [31:0] pat(int k); return 32'h5A00_0000 ^ (k * 32'h0001_0203); endfunction
  logic [31:0] q; bit stop = 0;
  initial begin
    repeat (20) @(posedge clk); rst = 0; repeat (400) @(posedge clk);
    want("MAGIC", GHCI_MAGIC, GHCI_MAGIC_VALUE, '1, 0); want("VERSION", GHCI_VERSION, 0, 0, 0); want("BOOT_CAPS", GHCI_BOOT_CAPS, 32'h11, 32'h11, 0);
    want("CPFW_STATUS", GHCI_CPFW_STATUS, 32'h9, 32'h1B, 0);
    for (int k = -16; k < W + 16; k++) begin mw(AREA + 4*k, pat(k)); mw(COPY + 4*k, pat(k + 5000)); end
    mw(FENCES, 0);
    rw(GHCI_RING_BASE_LO, B + RING); rw(GHCI_RING_BASE_HI, 0); rw(GHCI_RING_SIZE, 32'h0001_0000);
    rw(GHCI_IRQ_STATUS, 32'h7f); rw(GHCI_IRQ_ENABLE, 32'd1 << GHCI_IRQ_FENCE);
    rw(GHCI_CPFW_CTRL, 32'd1 << GHCI_CPFW_CTRL_RUN);
    want("CPFW_STATUS running", GHCI_CPFW_STATUS, 32'h0201, 32'hFF09, 400000); want("CPFW_VERSION", GHCI_CPFW_VERSION, 32'h0002_0001, '1, 0);
    rw(GHCI_CTRL, (32'd1 << GHCI_CTRL_RUN) | (32'd1 << GHCI_CTRL_IRQ_GLOBAL));
    go("fence alone");
    repeat (50) @(posedge clk);
    if (irq !== 1) begin errors++; $display("ERROR no interrupt"); end
    rw(GHCI_IRQ_STATUS, 32'h7f); repeat (10) @(posedge clk);
    if (irq !== 0) begin errors++; $display("ERROR the interrupt stays"); end
    fork begin : noise while (!stop) begin logic [31:0] z; mw('h200000 + 4*$urandom_range(0, 262143), $urandom); mr('h200000 + 4*$urandom_range(0, 262143), z); end end join_none
    setup(); go("MMU, session, mapping");
    mr('h74000, q); if (q !== 0) begin errors++; $display("ERROR the mapping's status is %h", q); end
    fill(AREA, 4*W, 32'hC0DE_1234); go("fill");
    copy(AREA, COPY, 4*W); go("copy");
    for (int k = 0; k < 8192; k++) scr[k] = 64'h1111_1111_2222_2222;
    map_screen(); go("map the screen");
    mr('h78000, q); if (q !== 0) begin errors++; $display("ERROR the screen mapping's status is %h", q); end
    fill('h80004, 4096, 32'h00FF_8040); go("fill on the screen");
    copy('h80004, 'h88010, 4096); go("copy on the screen");
    copy('h80004, COPY + 'h4000, 1024); go("screen to memory");
    for (int k = 0; k < 16384; k++) begin
      automatic logic [31:0] got = scr[k/2][32*(k%2)+:32], w = (k >= 1 && k < 1025) || (k >= 8196 && k < 9220) ? 32'h00FF_8040 : k%2 ? 32'h1111_1111 : 32'h2222_2222;
      if (got !== w) begin errors++; if (errors < 12) $display("ERROR screen word %0d is %h", k, got); end
    end
    for (int k = 0; k < 256; k++) begin mr(COPY + 'h4000 + 4*k, q); if (q !== 32'h00FF_8040) begin errors++; if (errors < 12) $display("ERROR from screen word %0d is %h", k, q); end end
    $display("%0d accesses to the screen", fb_n);
    // the same from a command buffer, as the Linux driver sends it (CMD_EXECUTE_COMMANDS): a fill and a barrier
    mw('h4E000, 32'h0543); mw('h4E004, COPY + 'h5000); mw('h4E008, 0); mw('h4E00C, 1024); mw('h4E010, 32'hBEEF_0032);
    mw('h4E014, 32'h0431); mw('h4E018, 32'h20); mw('h4E01C, 32'h1e); mw('h4E020, 32'h5d);
    put(32'h0432); put('h4E000); put(0); put(9); go("a command buffer");
    for (int k = 0; k < 256; k++) begin mr(COPY + 'h5000 + 4*k, q); if (q !== 32'hBEEF_0032) begin errors++; if (errors < 12) $display("ERROR the command buffer's word %0d is %h", k, q); end end
    stop = 1; repeat (200) @(posedge clk);
    for (int k = -16; k < W + 16; k++) begin
      mr(AREA + 4*k, q); if (q !== (k >= 0 && k < W ? 32'hC0DE_1234 : pat(k)))        begin errors++; if (errors < 12) $display("ERROR fill word %0d is %h", k, q); end
      mr(COPY + 4*k, q); if (q !== (k >= 0 && k < W ? 32'hC0DE_1234 : pat(k + 5000))) begin errors++; if (errors < 12) $display("ERROR copy word %0d is %h", k, q); end
    end
    want("FAULT_INFO", GHCI_FAULT_INFO, 0, '1, 0);
    if (outside != 0) begin errors++; $display("ERROR %0d accesses outside the test's memory", outside); end
    $display("%s: %0d errors, the GPU read %0d and wrote %0d doublewords", errors ? "FAIL" : "PASS", errors, gpu_rd, gpu_wr); $finish;
  end
  initial begin #100ms; $display("FAIL: timeout"); $finish; end
endmodule
