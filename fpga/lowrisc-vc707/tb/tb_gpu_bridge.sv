// See LICENSE for license details.
// tb_gpu_bridge: gpu_bridge.sv on the real cache (legend_cache), with the processor's data port, the SD card host and
// the GPU's memory master all at work in the same few lines. Of every doubleword bytes 0-2 are the processor's to
// write, 3-4 the SD host's and 5-7 the GPU's, so each knows what its own bytes must read as whatever the others do;
// at the end each reads all of it and must see what all three wrote. Also: accesses outside the memory get a
// decode error and change nothing; and the register port against a model of the GPU's slave.
// The cache is 16 lines here and the memory 64, so lines are thrown out all the time.
`timescale 1ns/1ps
module tb;
  localparam int LINES = 64, GL = 32, N = 20000;    // and GL lines more that are all the GPU's, written whole or in part
  logic clk = 0, rst = 1; always #5 clk = !clk;
  int errors = 0;
  function automatic void bad(string s); errors++; if (errors < 20) $display("%0t ERROR %s", $time, s); endfunction
  logic [7:0] ref_b [(LINES+GL)*64];

  // processor
  logic d_req = 0, d_we, d_gnt, d_rvalid; logic [29:0] d_addr; logic [63:0] d_wdata, d_rdata; logic [7:0] d_be;
  // SD host
  logic sreq = 0, swe, sgnt, srv; logic [29:0] saddr; logic [63:0] swd; logic [7:0] sbe;
  // device port
  logic x_req, x_we, x_gnt, x_rvalid; logic [29:0] x_addr; logic [63:0] x_wdata, x_rdata; logic [7:0] x_be; logic x_wide; logic [511:0] x_wline, x_rline; logic [63:0] x_wbe;
  // memory
  logic mem_req, mem_we, mem_ack = 0; logic [9:0] mem_addr; logic [511:0] mem_wdata, mem_rdata;
  logic [511:0] mem [128];
  legend_cache #(.LINES_LOG2(4), .ADDR_BITS(16), .MEM_SYNC(1'b1), .I_WIDE(1'b1), .D_LINK(1'b1)) u_cache (
      .clk, .rst, .i_req(1'b0), .i_addr('0), .i_gnt(), .i_rvalid(), .i_rdata(),
      .d_req, .d_we, .d_addr(d_addr[15:0]), .d_wdata, .d_be, .d_gnt, .d_rvalid, .d_rdata,
      .d2_req(1'b0), .d2_we(1'b0), .d2_off('0), .d2_wdata('0), .d2_be('0), .d2_rdata(),
      .e_req(x_req), .e_we(x_we), .e_addr(x_addr[15:0]), .e_wdata(x_wdata), .e_be(x_be), .e_gnt(x_gnt), .e_rvalid(x_rvalid), .e_rdata(x_rdata), .e_wide(x_wide), .e_wline(x_wline), .e_wbe(x_wbe), .e_rline(x_rline),
      .mem_req, .mem_we, .mem_addr, .mem_wdata, .mem_ack, .mem_rdata,
      .stat_rd_count(), .stat_rd_cycles(), .stat_wr_count(), .stat_wr_cycles(), .stat_rd_max(), .stat_wr_max());
  initial forever begin
    @(posedge clk);
    if (!rst && mem_req != mem_ack) begin
      repeat ($urandom_range(1, 12)) @(posedge clk);
      if (mem_addr >= LINES + GL) bad($sformatf("memory line %h", mem_addr));
      else if (mem_we) mem[mem_addr[6:0]] = mem_wdata; else mem_rdata <= mem[mem_addr[6:0]];
      mem_ack <= mem_req;
    end
  end

  // the GPU's side
  logic awid, awv = 0, awr, wv = 0, wr, bid, bv, arid, arv = 0, arr, rid, rv; logic bready = 0, rready = 0;
  logic [63:0] awa, ara, wstrb; logic [511:0] wd, rd; logic [1:0] bresp, rresp;
  logic rq = 0, rwe, rack; logic [14:0] raddr; logic [7:0] rbe; logic [63:0] rwd, rrd;
  logic [16:0] s_awaddr, s_araddr; logic s_awvalid, s_awready, s_wvalid, s_wready, s_bvalid, s_arvalid, s_arready, s_rvalid;
  logic [63:0] s_wdata, s_rdata; logic [7:0] s_wstrb;
  // the display's port: a model of the frame buffer, shared by the arbiter with a processor (bytes 0-3 of each doubleword
  // of its first lines are the processor's, 4-7 the GPU's)
  localparam int FBL = 16;       // (lines: the first half of them in the first buffer, the rest at the second's beginning)
  logic [63:0] fbm [FBL*8], fbr [FBL*8];
  logic gf_req, gf_we, gf_ack, cf_req = 0, cf_we, cf_ack, v_req, v_b, v_ack = 0; logic [17:0] gf_addr; logic [19:0] cf_addr; logic [63:0] gf_be; logic [7:0] cf_be; logic [511:0] gf_wd, v_l; logic [63:0] cf_wd, v_q;
  gpu_fb_arb arb (.clk, .rst, .a_req(cf_req), .b_req(gf_req), .a_ack(cf_ack), .b_ack(gf_ack), .req(v_req), .sel_b(v_b), .ack(v_ack));
  initial forever begin
    @(posedge clk);
    if (v_req && !v_ack) begin
      automatic logic [19:0] a = v_b ? {gf_addr[16:0], 3'b000} + (gf_addr[17] ? 20'(FBL*4) : 20'd0) : cf_addr; automatic logic w = v_b ? gf_we : cf_we;
      repeat ($urandom_range(0, 6)) @(posedge clk);
      if (a >= FBL*8 || (v_b && gf_addr[16:0] >= FBL/2)) bad($sformatf("frame buffer doubleword %h", a));
      else if (v_b) for (int k = 0; k < 8; k++) begin
        if (w) for (int b = 0; b < 8; b++) if (gf_be[8*k+b]) fbm[a+k][8*b+:8] = gf_wd[64*k+8*b+:8];
        v_l[64*k+:64] <= fbm[a+k];
      end else begin if (w) for (int b = 0; b < 8; b++) if (cf_be[b]) fbm[a][8*b+:8] = cf_wd[8*b+:8]; v_q <= fbm[a]; end
      v_ack <= 1; do @(posedge clk); while (v_req); v_ack <= 0;
    end
  end
  function automatic logic [63:0] scrn(input int n); return n < FBL/2 ? 64'h4080_0000 + 64*n : 64'h4100_0000 + 64*(n - FBL/2); endfunction
  task automatic cfb(input int a, input logic w);
    @(negedge clk); cf_req = 1; cf_we = w; cf_addr = 20'(a); cf_be = 8'h0f; cf_wd = {$urandom, $urandom};
    if (w) fbr[a][31:0] = cf_wd[31:0];
    while (!cf_ack) @(negedge clk);
    if (!w && v_q[31:0] !== fbr[a][31:0]) bad($sformatf("cpu reads %h of the screen at %h, not %h", v_q[31:0], a, fbr[a][31:0]));
    cf_req = 0; while (cf_ack) @(negedge clk);
  endtask
  gpu_bridge dut (.clk, .rst, .fb_req(gf_req), .fb_we(gf_we), .fb_addr(gf_addr), .fb_be(gf_be), .fb_wdata(gf_wd), .fb_ack(gf_ack), .fb_rdata(v_l), .req(rq), .we(rwe), .addr(raddr), .be(rbe), .wdata(rwd), .ack(rack), .rdata(rrd),
      .s_awaddr, .s_awvalid, .s_awready, .s_wdata, .s_wstrb, .s_wvalid, .s_wready, .s_bvalid, .s_araddr, .s_arvalid, .s_arready, .s_rdata, .s_rvalid,
      .m_awid(awid), .m_awaddr(awa), .m_awvalid(awv), .m_awready(awr), .m_wdata(wd), .m_wstrb(wstrb), .m_wvalid(wv), .m_wready(wr),
      .m_bid(bid), .m_bresp(bresp), .m_bvalid(bv), .m_bready(bready), .m_arid(arid), .m_araddr(ara), .m_arvalid(arv), .m_arready(arr),
      .m_rid(rid), .m_rdata(rd), .m_rresp(rresp), .m_rvalid(rv), .m_rready(rready),
      .sd_x_req(sreq), .sd_x_we(swe), .sd_x_addr(saddr), .sd_x_wdata(swd), .sd_x_be(sbe), .sd_x_gnt(sgnt), .sd_x_rvalid(srv),
      .x_req, .x_we, .x_addr, .x_wdata, .x_be, .x_gnt, .x_rvalid, .x_wide, .x_wline, .x_wbe, .x_rline);

  localparam logic [7:0] CPU = 8'h07, SD = 8'h18, GPU = 8'he0;
  function automatic void chk(string who, int a, logic [63:0] q, logic [7:0] mask);
    for (int b = 0; b < 8; b++) if (mask[b] && q[8*b+:8] !== ref_b[a + b]) bad($sformatf("%s reads %h at %h byte %0d, not %h", who, q[8*b+:8], a, b, ref_b[a + b]));
  endfunction
  function automatic void put(int a, logic [63:0] d, logic [7:0] be); for (int b = 0; b < 8; b++) if (be[b]) ref_b[a + b] = d[8*b+:8]; endfunction

  task automatic cpu(input int a, input logic we, input logic [7:0] be, input logic [7:0] mask);
    @(negedge clk); d_req = 1; d_we = we; d_addr = 30'(a); d_be = be; d_wdata = {$urandom, $urandom};
    forever begin #4; if (d_gnt) break; @(negedge clk); end
    if (we) put(a, d_wdata, be);
    @(negedge clk); d_req = 0;
    if (!we) begin while (1) begin #4; if (d_rvalid) break; @(negedge clk); end chk("cpu", a, d_rdata, mask); end
  endtask
  task automatic sdh(input int a, input logic we, input logic [7:0] be, input logic [7:0] mask);
    @(negedge clk); sreq = 1; swe = we; saddr = 30'(a); sbe = be; swd = {$urandom, $urandom};
    forever begin #4; if (sgnt) break; @(negedge clk); end
    if (we) put(a, swd, be);
    @(negedge clk); sreq = 0;
    if (!we) begin while (1) begin #4; if (srv) break; @(negedge clk); end chk("sd", a, x_rdata, mask); end
  endtask
  task automatic grd(input logic [63:0] a, input logic id, input logic ok, input logic [7:0] mask);
    @(negedge clk); arv = 1; ara = a; arid = id;
    forever begin #4; if (arr) break; @(negedge clk); end
    @(negedge clk); arv = 0; ara = 'x;
    forever begin rready = 1'($urandom); #4; if (rv && rready) break; @(negedge clk); end
    if (rid !== id || rresp !== (ok ? 2'b00 : 2'b11)) bad($sformatf("gpu read %h: id %b resp %b", a, rid, rresp));
    if (ok) for (int w = 0; w < 8; w++)
      if (a[31]) chk("gpu", int'(a[12:0]) + 8*w, rd[64*w+:64], mask);
      else if (rd[64*w+32+:32] !== fbr[(a[24] ? FBL*4 : 0) + a[9:3] + w][63:32]) bad($sformatf("gpu reads %h of the screen at %h, not %h", rd[64*w+32+:32], a + 8*w, fbr[(a[24] ? FBL*4 : 0) + a[9:3] + w][63:32]));
    @(negedge clk); rready = 0;
  endtask
  task automatic gwr(input logic [63:0] a, input logic id, input logic ok);
    logic [511:0] dd; logic [63:0] ss; logic aw_done, w_done;
    for (int i = 0; i < 16; i++) dd[32*i+:32] = $urandom;
    for (int w = 0; w < 8; w++) ss[8*w+:8] = ($urandom_range(0, 2) == 0) ? 8'h00 : 8'($urandom) & (a[31] ? GPU : 8'hf0);
    if (a[31] && a[12]) ss = $urandom_range(0, 2) != 0 ? '1 : {$urandom, $urandom};
    aw_done = 0; w_done = 0;
    while (!(aw_done && w_done)) begin
      @(negedge clk);
      awv = !aw_done && $urandom_range(0, 1) == 1 || awv; wv = !w_done && $urandom_range(0, 1) == 1 || wv; awa = a; awid = id; wd = dd; wstrb = ss;
      if (aw_done) awv = 0; if (w_done) wv = 0;
      #4; if (awv && awr) aw_done = 1; if (wv && wr) w_done = 1;
    end
    @(negedge clk); awv = 0; wv = 0; wd = 'x; wstrb = 'x;
    forever begin bready = 1'($urandom); #4; if (bv && bready) break; @(negedge clk); end
    if (bid !== id || bresp !== (ok ? 2'b00 : 2'b11)) bad($sformatf("gpu write %h: id %b resp %b", a, bid, bresp));
    if (ok) for (int w = 0; w < 8; w++)
      if (a[31]) put(int'(a[12:0]) + 8*w, dd[64*w+:64], ss[8*w+:8]);
      else for (int b = 0; b < 8; b++) if (ss[8*w+b]) fbr[(a[24] ? FBL*4 : 0) + a[9:3] + w][8*b+:8] = dd[64*w+8*b+:8];
    @(negedge clk); bready = 0;
  endtask

  // the GPU's register slave as atg_top has it (am_axi_regs): words, the odd one alone on both halves
  logic [31:0] regs [32768]; logic awf = 0, wf = 0; logic [16:0] qaw; logic [63:0] qwd; logic [7:0] qst;
  assign s_awready = !awf, s_wready = !wf, s_arready = 1'b1;
  always @(posedge clk) begin
    s_bvalid <= 0; s_rvalid <= 0;
    if (s_awvalid && s_awready) begin awf <= 1; qaw <= s_awaddr; end
    if (s_wvalid && s_wready) begin wf <= 1; qwd <= s_wdata; qst <= s_wstrb; end
    if (awf && wf && $urandom_range(0, 3) == 0) begin
      awf <= 0; wf <= 0; s_bvalid <= 1;
      for (int b = 0; b < 8; b++) if (qst[b]) regs[{qaw[16:3], 1'(b >> 2)}][8*(b & 3)+:8] <= qwd[8*b+:8];
    end
    if (s_arvalid && s_arready) begin s_rvalid <= 1; s_rdata <= s_araddr[2] ? {2{regs[s_araddr[16:2]]}} : {regs[{s_araddr[16:3], 1'b1}], regs[{s_araddr[16:3], 1'b0}]}; end
    if (rst) begin awf <= 0; wf <= 0; s_bvalid <= 0; s_rvalid <= 0; end
  end
  task automatic rgw(input logic [14:0] a, input logic w, input logic [31:0] v);
    @(negedge clk); rq = 1; rwe = w; raddr = a; rbe = !w ? 8'h00 : a[0] ? 8'hf0 : 8'h0f; rwd = {v, v};
    while (!rack) @(negedge clk);
    if (!w && (a[0] ? rrd[63:32] : rrd[31:0]) !== v) bad($sformatf("register %h reads %h, not %h", a, rrd, v));
    rq = 0; while (rack) @(negedge clk);
  endtask

  int whole = 0;
  always @(posedge clk) if (u_cache.state == 5 && u_cache.fill_full) whole++;
  initial begin
    for (int i = 0; i < LINES + GL; i++) for (int b = 0; b < 64; b++) begin logic [7:0] v; v = 8'($urandom); mem[i][8*b+:8] = v; ref_b[64*i+b] = v; end
    for (int i = 0; i < FBL*8; i++) begin fbm[i] = {$urandom, $urandom}; fbr[i] = fbm[i]; end
    repeat (20) @(posedge clk); rst = 0; repeat (600) @(posedge clk);
    fork
      repeat (N) begin cpu(8*$urandom_range(0, LINES*8-1), 1'($urandom), 8'($urandom) & CPU, CPU); repeat ($urandom_range(0, 3)) @(posedge clk); end
      repeat (N/4) cfb($urandom_range(0, FBL*8-1), 1'($urandom));
      repeat (N/4) begin sdh(8*$urandom_range(0, LINES*8-1), 1'($urandom), 8'($urandom) & SD, SD); repeat ($urandom_range(0, 30)) @(posedge clk); end
      // (reads and writes on their own channels at the same time: what a read sees of a write on its way is either
      // value, so the reader keeps to the lines of the other half, and they change over)
      for (int h = 0; h < 8; h++) fork
        repeat (N/64) begin automatic logic ok = $urandom_range(0, 19) != 0; if ($urandom_range(0, 2) == 0) gwr(64'h8000_1000 + 64*(2*$urandom_range(0, GL/2-1) + (h & 1)), 1'($urandom), 1); gwr(ok && $urandom_range(0, 2) == 0 ? scrn(2*$urandom_range(0, FBL/2-1) + (h & 1)) : (ok ? 64'h8000_0000 : $urandom_range(0, 1) ? 64'h40ff_ffc0 : 64'h1_8000_0000) + 64*(ok ? 2*$urandom_range(0, LINES/2-1) + (h & 1) : 0), 1'($urandom), ok); end
        repeat (N/64) begin automatic logic ok = $urandom_range(0, 19) != 0; if ($urandom_range(0, 2) == 0) grd(64'h8000_1000 + 64*(2*$urandom_range(0, GL/2-1) + (~h & 1)), 1'($urandom), 1, 8'hff); grd(ok && $urandom_range(0, 2) == 0 ? scrn(2*$urandom_range(0, FBL/2-1) + (~h & 1)) : (ok ? 64'h8000_0000 : $urandom_range(0, 1) ? 64'hc000_0000 : 64'h2_8000_0000) + 64*(2*$urandom_range(0, LINES/2-1) + (~h & 1)), 1'($urandom), ok, GPU); end
      join
      begin
        logic [31:0] m [64];
        for (int i = 0; i < 64; i++) begin m[i] = $urandom; rgw(15'(i*509), 1, m[i]); end
        repeat (2000) begin automatic int i = $urandom_range(0, 63); if ($urandom_range(0, 1)) begin m[i] = $urandom; rgw(15'(i*509), 1, m[i]); end else rgw(15'(i*509), 0, m[i]); end
      end
    join
    for (int i = 0; i < LINES + GL; i++) begin
      for (int w = 0; w < 8; w++) begin cpu(64*i + 8*w, 0, 0, 8'hff); sdh(64*i + 8*w, 0, 0, 8'hff); end
      grd(64'h8000_0000 + 64*i, 0, 1, 8'hff);
    end
    for (int i = 0; i < FBL*8; i++) if (fbm[i] !== fbr[i]) bad($sformatf("the screen's doubleword %0d is %h, not %h", i, fbm[i], fbr[i]));
    if (whole < 100) bad("too few whole lines taken without a fetch");
    $display("%s: %0d errors at %0t, %0d whole lines not fetched", errors ? "FAIL" : "PASS", errors, $time, whole); $finish;
  end
  initial begin #200ms; $display("FAIL: timeout"); $finish; end
endmodule
