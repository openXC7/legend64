// See LICENSE for license details.
// gpu_periph: the Lumiere GPU (atg_top, https://github.com/awemorris/lumiere-gpu, zlib licence; not part of this
// repository, see README) as a device of the legend64 system: 128 KiB of registers on the register port, its memory
// traffic through the cache (gpu_bridge.sv), one interrupt. It draws into main memory and the display's frame
// buffer: no memory and no display of its own. Which blocks it has comes from the atg_config.vh found on the include path.
`default_nettype none
module gpu_periph #(
    parameter IMEM = "", parameter DMEM_B0 = "", parameter DMEM_B1 = "", parameter DMEM_B2 = "", parameter DMEM_B3 = "",  // its firmware
    parameter integer CLK_HZ = 100_000_000,
    parameter integer MEM_BITS = 30
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          req,
    input  wire          we,
    input  wire  [14:0]  addr,
    input  wire  [7:0]   be,
    input  wire  [63:0]  wdata,
    output wire          ack,
    output wire  [63:0]  rdata,
    output logic         irq,
    // the frame buffer, on the display's port
    output wire          fb_req,
    output wire          fb_we,
    output wire  [17:0]  fb_addr,
    output wire  [63:0]  fb_be,
    output wire  [511:0] fb_wdata,
    input  wire          fb_ack,
    input  wire  [511:0] fb_rdata,
    input  wire          sd_x_req,
    input  wire          sd_x_we,
    input  wire  [29:0]  sd_x_addr,
    input  wire  [63:0]  sd_x_wdata,
    input  wire  [7:0]   sd_x_be,
    output wire          sd_x_gnt,
    output wire          sd_x_rvalid,
    output wire          x_req,
    output wire          x_we,
    output wire  [29:0]  x_addr,
    output wire  [63:0]  x_wdata,
    output wire  [7:0]   x_be,
    input  wire          x_gnt,
    input  wire          x_rvalid,
    output wire          x_wide,
    output wire  [511:0] x_wline,
    output wire  [63:0]  x_wbe,
    input  wire  [511:0] x_rline
);
  (* max_fanout = 2000 *) logic rst_n = 1'b0;
  logic irq_g;
  always_ff @(posedge clk) begin rst_n <= !rst; irq <= irq_g && rst_n; end

  wire [16:0]  s_awaddr, s_araddr;
  wire         s_awvalid, s_awready, s_wvalid, s_wready, s_bvalid, s_arvalid, s_arready, s_rvalid;
  wire [63:0]  s_wdata, s_rdata, m_awaddr, m_araddr, m_wstrb;
  wire [7:0]   s_wstrb;
  wire         m_awid, m_awvalid, m_awready, m_wvalid, m_wready, m_bid, m_bvalid, m_bready;
  wire         m_arid, m_arvalid, m_arready, m_rid, m_rvalid, m_rready;
  wire [1:0]   m_bresp, m_rresp;
  wire [511:0] m_wdata, m_rdata;

  gpu_bridge #(.MEM_BITS(MEM_BITS)) u_bridge (.clk, .rst(!rst_n), .*);

  atg_top #(
      .LINE_BYTES(64), .LINE_SHIFT(6), .DATA_W(512), .S_ID_W(1), .S_LEN_W(8), .GCLK_HZ(CLK_HZ),
      .CPU_IMEM_INIT(IMEM), .CPU_DMEM_INIT_B0(DMEM_B0), .CPU_DMEM_INIT_B1(DMEM_B1),
      .CPU_DMEM_INIT_B2(DMEM_B2), .CPU_DMEM_INIT_B3(DMEM_B3),
      .CPU_IMEM_WORDS(32768), .CPU_DMEM_WORDS(16384),
      .EXT_CLIENT(0), .HAS_JTAG(0), .HAS_DISP(0), .HAS_SECONDARY_RING(1)   // (CMD_EXECUTE_COMMANDS: the Linux driver sends everything by it)
  ) u_gpu (
      .clk, .rst_n, .irq(irq_g),
      .mem_ready(1'b1),          // (the monitor has the memory working before anything talks to the GPU)
      .win_en(),
      .s_awaddr, .s_awid(1'b0), .s_awvalid, .s_awready, .s_wdata, .s_wstrb, .s_wlast(1'b1), .s_wvalid, .s_wready,
      .s_bid(), .s_bresp(), .s_bvalid, .s_bready(1'b1),
      .s_araddr, .s_arid(1'b0), .s_arlen(8'd0), .s_arvalid, .s_arready,
      .s_rdata, .s_rid(), .s_rresp(), .s_rlast(), .s_rvalid, .s_rready(1'b1),
      .m_awid, .m_awaddr, .m_awlen(), .m_awsize(), .m_awburst(), .m_awcache(), .m_awprot(), .m_awvalid, .m_awready,
      .m_wdata, .m_wstrb, .m_wlast(), .m_wvalid, .m_wready, .m_bid, .m_bresp, .m_bvalid, .m_bready,
      .m_arid, .m_araddr, .m_arlen(), .m_arsize(), .m_arburst(), .m_arcache(), .m_arprot(), .m_arvalid, .m_arready,
      .m_rid, .m_rdata, .m_rresp, .m_rlast(1'b1), .m_rvalid, .m_rready,
      .xr_wr(), .xr_waddr(), .xr_wdata(), .xr_wstrb(), .xr_rd(), .xr_raddr(), .xr_rdata(32'h0),
      .x_req_valid(1'b0), .x_req_ready(), .x_req_write(1'b0), .x_req_line('0), .x_req_be('0), .x_req_wdata('0), .x_req_tag(8'h0),
      .x_rsp_valid(), .x_rsp_write(), .x_rsp_tag(), .x_rsp_rdata(), .x_rsp_error(), .x_vsync(1'b0),
      .j_wr(1'b0), .j_waddr(17'h0), .j_wdata(32'h0), .j_wstrb(4'h0), .j_rd(1'b0), .j_raddr(17'h0), .j_rdata(), .j_busy(),
      .pclk(1'b0), .prst_n(1'b0), .scl_i(1'b1), .sda_i(1'b1)
  );
endmodule
`default_nettype wire
