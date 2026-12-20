// See LICENSE for license details.
// chip_top for the VC707 with legend64 in the place of Rocket: the legend64 system as its own repository has
// it on this board (fpga/rtl/legend64_vc707.sv there, from which this file is taken: the core, its cache,
// 1 GiB of DDR3 through LiteDRAM, SGMII Ethernet, the 16550 UART, the configuration flash) with lowRISC's SD
// host (src/main/verilog/sd_top.sv, in sd_periph.sv) on its register port:
//   0x4000_8000  the SD host's registers, a doubleword each     0x4000_c000  its 4 KiB buffer
//   PLIC source 4: the SD host's interrupt
// and lowRISC's text display (src/main/verilog/fstore2.v, in video_periph.sv) on the HDMI connector:
//   0x4000_4000  the text, 16 KiB     0x4000_e000  the display's registers and palette     0x4000_f000  its font
//   0x4010_0000  the graphics' frame buffer, 1024 x 768 bytes
// The memory controller's registers stay at 0x4000_0000.
// legend_freq: the frequency of clk in hertz, measured against a reference clock of known
// frequency: a gate that turns over every eighth of a second of the reference is counted in clk.
// The result reads zero until the first whole gate has passed, and is good to +-8 Hz. Software
// reads it (the SoC's register 0x2000_0014), so nothing has to be told what the core clock is:
// a bitstream whose MMCM is reprogrammed still reports, and gives Linux, its true clock.
module legend_freq #(
    parameter int unsigned REF_HZ = 100_000_000
) (
    input  wire        ref_clk,
    input  wire        ref_rst,
    input  wire        clk,
    input  wire        rst,
    output reg  [31:0] hz
);
  reg [27:0] r_cnt;
  reg        gate;
  // ref_rst may come from another clock (the controller's reset, when the reference is the board's
  // 200 MHz): it is taken through two flip-flops here, and the constraints declare the crossing
  (* ASYNC_REG = "TRUE" *) reg [1:0] rrst_s = 2'b11;
  always @(posedge ref_clk) rrst_s <= {rrst_s[0], ref_rst};
  always @(posedge ref_clk) begin
    if (rrst_s[1]) begin
      r_cnt <= 28'd0; gate <= 1'b0;
    end else if (r_cnt == REF_HZ / 8 - 1) begin
      r_cnt <= 28'd0; gate <= !gate;
    end else r_cnt <= r_cnt + 28'd1;
  end
  (* ASYNC_REG = "TRUE" *) reg [2:0] g_s;
  reg [28:0] cnt;
  reg        seen;
  always @(posedge clk) begin
    g_s <= {g_s[1:0], gate};
    if (rst) begin
      g_s <= 3'b000; cnt <= 29'd0; seen <= 1'b0; hz <= 32'd0;
    end else if (g_s[2] != g_s[1]) begin
      if (seen) hz <= {cnt, 3'b000};
      seen <= 1'b1;
      cnt  <= 29'd1;
    end else cnt <= cnt + 29'd1;
  end
endmodule

module chip_top #(
    parameter real         SYS_DIV  = 20.0,
    parameter bit          LITEDRAM = 1'b0,    // 0: Xilinx memory interface, 1: LiteDRAM
    parameter int unsigned CLK_HZ   = 50_000_000,
    parameter logic [31:0] BUILD_ID = 32'h0,
    parameter              BOOT_HEX = "boot.hex",
    parameter int          CACHE_LINES_LOG2 = 10,
    parameter int          TLB_ENTRIES      = 8,
    parameter int          TX_IFG           = 12,    // Ethernet transmit inter-frame gap, bytes
    parameter bit          RECONFIG         = 1'b1,  // software can reload the FPGA from flash (ICAPE2)
    // The core on the memory controller's own clock (LiteDRAM only): no MMCM, no synchronisers
    // between cache and controller, and the DDR3 pins at four times the core clock whatever
    // that is -- changing the controller PLL's dividers changes both together. SYS_DIV is unused.
    parameter bit          SYNC_CLK         = 1'b0,
    parameter bit          DUAL_ISSUE       = 1'b0,  // the core takes two instructions a cycle (see legend64)
    parameter bit          LATE_ALU         = 1'b1,  // with DUAL_ISSUE: see legend64
    parameter bit          LINKED_MEM       = 1'b1,  // with DUAL_ISSUE: see legend64
    parameter bit          SDCARD           = 1'b1,  // the SD card slot (sd_periph.sv); 0: its pins are left alone
    parameter bit          VIDEO            = 1'b1,  // the text display on HDMI (video_periph.sv); 0: its pins are idle
`ifdef LEGEND_GPU
    parameter bit          GPU              = 1'b1,  // the Lumiere GPU (gpu_periph.sv)
    parameter              GPU_FW           = "",    // its firmware: the images' path up to .imem.hex, .dmem.b0.hex ...
`else
    parameter bit          GPU              = 1'b0,
`endif
    // The HDMI pixel clock, from an MMCM of its own on the board's 200 MHz: 200 / PIX_DIVCLK * PIX_MULT / PIX_DIV,
    // which PIX_HZ must say (148.5 MHz as it stands: 1920 x 1080 at 60 Hz). It has nothing to do with the
    // system clock or the memory's; the display's timing registers are the software's to set for it.
    parameter int          PIX_DIVCLK       = 10,
    parameter real         PIX_MULT         = 37.125,
    parameter real         PIX_DIV          = 5.000,
    parameter int unsigned PIX_HZ           = 148_500_000,
    parameter bit          RVV              = 1'b0   // the core has the vector extension (legend64_vec.sv, VLEN 128)
) (
    input  wire        sys_clk_p,
    input  wire        sys_clk_n,
    input  wire        sys_rst,         // CPU_RESET button, active high
    output wire [7:0]  LED,
    input  wire [7:0]  GPIO_DIP_SW,
    input  wire [4:0]  GPIO_SW,
    input  wire        UART_RX,
    output wire        UART_TX,

    inout  wire [63:0] ddr3_dq,
    inout  wire [7:0]  ddr3_dqs_n,
    inout  wire [7:0]  ddr3_dqs_p,
    output wire [13:0] ddr3_addr,
    output wire [2:0]  ddr3_ba,
    output wire        ddr3_ras_n,
    output wire        ddr3_cas_n,
    output wire        ddr3_we_n,
    output wire        ddr3_reset_n,
    output wire [0:0]  ddr3_ck_p,
    output wire [0:0]  ddr3_ck_n,
    output wire [0:0]  ddr3_cke,
    output wire [0:0]  ddr3_cs_n,
    output wire [7:0]  ddr3_dm,
    output wire [0:0]  ddr3_odt,

    input  wire        sgmii_rxp,
    input  wire        sgmii_rxn,
    output wire        sgmii_txp,
    output wire        sgmii_txn,
    input  wire        sgmii_refclk_p,
    input  wire        sgmii_refclk_n,
    output wire        eth_rst_n,
    output wire        phy_mdc,         // the PHY's management interface (U50, at address 7)
    inout  wire        phy_mdio,

    // the configuration flash (linear BPI, 16 bits wide). The two address lines above these
    // belong to switch SW11, which picks one of four 32 MiB images.
    output wire [23:0] bpi_addr,        // bit n is flash pin A<n+1>
    inout  wire [15:0] bpi_dq,
    output wire        bpi_ce_n,
    output wire        bpi_oe_n,
    output wire        bpi_we_n,
    output wire        bpi_adv_n,

    // the SD card slot (U29, through the level shifter U31): native SD mode, four data lines
    output wire        sdio_clk,
    inout  wire        sdio_cmd,
    inout  wire [3:0]  sdio_dat,
    input  wire        sdio_det,
    // HDMI (ADV7511, U48) and the I2C bus it is set up over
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
  // ------------------------------------------------------------------ memory controller
  // Either the Xilinx memory interface (calibrates itself in hardware) or a LiteDRAM core
  // (fpga/litedram: the boot monitor initialises and levels it through its control port).
  // Both give a controller clock mem_clk, from which the system clocks are derived.
  wire         mem_clk, mem_rst, calib_done;
  wire         clk_ref200;   // the board's 200 MHz clock, where the controller does not hide it (LiteDRAM)
  wire         mem_req, mem_we, mem_ack;
  wire [23:0]  mem_addr;
  wire [511:0] mem_wdata, mem_rdata;
  // The register port at 0x4000_0000: the memory controller's registers (dcsr_*: LiteDRAM's, a handshake
  // into its clock), and in the last 4 KiB (0x4000_f000) the SD host's, which is on the core's clock. The
  // port's address is steady from before its request until after the answer, and a new request waits for
  // every acknowledge to have gone.
  wire         soc_dcsr_req, dcsr_we, dcsr_ack;
  wire [22:0]  dcsr_addr_w;                     // 32 MiB of register port: the first 64 KiB as before,
  wire [13:0]  dcsr_addr = dcsr_addr_w[13:0];   // the frame buffer's two buffers in the middle (0x4080_0000 and 0x4100_0000, 8 MiB each)
  wire         dcsr_low  = dcsr_addr_w[22:14] == 9'd0;
  wire         fb_sel    = VIDEO && (dcsr_addr_w[22] ^ dcsr_addr_w[21]);
  // the display's turns at the memory controller's native port (the frame buffer is in the main memory)
  wire         v_cmd_valid, v_cmd_we, v_cmd_ready, v_wd_valid, v_wd_ready, v_rd_valid;
  wire [23:0]  v_cmd_addr;
  wire [511:0] v_wd_data, v_rd_data;
  wire [63:0]  v_wd_we;
  wire [7:0]   v_cfg;
  wire [31:0]  dcsr_wdata, dcsr_rdata;
  // (the display has the 16 KiB the memory controller's registers leave free, and for its registers and font the
  // last 8 KiB, where the SD host's buffer would only be seen again)
  wire         vid_sel  = fb_sel || (VIDEO && dcsr_low && (dcsr_addr[13:12] == 2'b01 || dcsr_addr[13:11] == 3'b111));
  wire         sd_sel   = SDCARD && dcsr_low && dcsr_addr[13] && !vid_sel;
  // The memory controller's registers are the first 64 KiB only. An access between them and the frame buffer
  // (0x4001_0000 to 0x407f_ffff, where the frame buffers of earlier bitstreams were) is answered and does nothing:
  // passed on, it would be an access of a controller register (the address's low bits), and a kernel that
  // still clears the old frame buffer would be writing the DDR3 controller's set-up.
  wire         dcsr_req  = soc_dcsr_req && dcsr_low && !sd_sel && !vid_sel;
  // the GPU's 128 KiB of registers at 0x4010_0000 (gpu_periph.sv)
  wire         gpu_sel   = GPU && dcsr_addr_w[22:15] == 8'b00001000;
  wire         dcsr_none = soc_dcsr_req && !dcsr_low && !fb_sel && !gpu_sel;
  reg          none_ack  = 1'b0;

  generate if (!LITEDRAM) begin : g_mig
    wire [27:0]  app_addr;
    wire [2:0]   app_cmd;
    wire         app_en, app_wdf_end, app_wdf_wren, app_rd_data_valid, app_rdy, app_wdf_rdy;
    wire [511:0] app_wdf_data, app_rd_data;
    wire [63:0]  app_wdf_mask;

    ddr3_mig u_mig (
        .ddr3_dq, .ddr3_dqs_n, .ddr3_dqs_p, .ddr3_addr, .ddr3_ba, .ddr3_ras_n, .ddr3_cas_n, .ddr3_we_n,
        .ddr3_reset_n, .ddr3_ck_p, .ddr3_ck_n, .ddr3_cke, .ddr3_cs_n, .ddr3_dm, .ddr3_odt,
        .sys_clk_p, .sys_clk_n,
        .app_addr, .app_cmd, .app_en, .app_wdf_data, .app_wdf_end, .app_wdf_mask, .app_wdf_wren,
        .app_rd_data, .app_rd_data_end(), .app_rd_data_valid, .app_rdy, .app_wdf_rdy,
        .app_sr_req(1'b0), .app_ref_req(1'b0), .app_zq_req(1'b0),
        .app_sr_active(), .app_ref_ack(), .app_zq_ack(),
        .ui_clk(mem_clk), .ui_clk_sync_rst(mem_rst), .init_calib_complete(calib_done), .device_temp(),
        .sys_rst
    );
    mig_line_adapter u_adapter (
        .ui_clk(mem_clk), .ui_rst(mem_rst),
        .req(mem_req), .we(mem_we), .line(mem_addr), .wdata(mem_wdata), .ack(mem_ack), .rdata(mem_rdata),
        .app_addr, .app_cmd, .app_en, .app_wdf_data, .app_wdf_end, .app_wdf_mask, .app_wdf_wren,
        .app_rd_data, .app_rd_data_valid, .app_rdy, .app_wdf_rdy
    );
    assign clk_ref200 = 1'b0;
    assign dcsr_ack   = dcsr_req;     // no controller registers
    assign dcsr_rdata = 32'h0;
    assign v_cmd_ready = 1'b1; assign v_wd_ready = 1'b1; assign v_rd_valid = 1'b0; assign v_rd_data = 512'h0;   // (no frame buffer)
  end else begin : g_ld
    wire         clk200, init_done;
    wire         cmd_valid, cmd_we, cmd_ready, wd_valid, wd_ready, rd_valid, rd_ready;
    wire [23:0]  cmd_addr;
    wire [511:0] wd_data, rd_data;
    wire [63:0]  wd_we;
    // (the cache's adapter's side of ddr_share: the controller's port is between the two of them)
    wire         a_cmd_valid, a_cmd_we, a_cmd_ready, a_wd_valid, a_wd_ready, a_rd_valid;
    wire [23:0]  a_cmd_addr;
    wire [511:0] a_wd_data;
    wire [63:0]  a_wd_we;
    assign rd_ready  = 1'b1;
    assign v_rd_data = rd_data;
    ddr_share u_share (
        .clk(mem_clk), .rst(mem_rst), .cfg(v_cfg),
        .a_cmd_valid, .a_cmd_we, .a_cmd_addr, .a_cmd_ready, .a_wd_valid, .a_wd_data, .a_wd_we, .a_wd_ready, .a_rd_valid,
        .b_cmd_valid(v_cmd_valid && VIDEO), .b_cmd_we(v_cmd_we), .b_cmd_addr(v_cmd_addr), .b_cmd_ready(v_cmd_ready),
        .b_wd_valid(v_wd_valid), .b_wd_data(v_wd_data), .b_wd_we(v_wd_we), .b_wd_ready(v_wd_ready), .b_rd_valid(v_rd_valid),
        .m_cmd_valid(cmd_valid), .m_cmd_we(cmd_we), .m_cmd_addr(cmd_addr), .m_cmd_ready(cmd_ready),
        .m_wd_valid(wd_valid), .m_wd_data(wd_data), .m_wd_we(wd_we), .m_wd_ready(wd_ready), .m_rd_valid(rd_valid));
    wire [29:0]  wb_adr;
    wire [31:0]  wb_dat_w, wb_dat_r;
    wire [3:0]   wb_sel;
    wire         wb_cyc, wb_stb, wb_we, wb_ack;

    IBUFDS u_ibuf_clk (.I(sys_clk_p), .IB(sys_clk_n), .O(clk200));
    assign clk_ref200 = clk200;
    litedram_core u_litedram (
        .clk(clk200), .rst(sys_rst), .pll_locked(), .user_clk(mem_clk), .user_rst(mem_rst),
        .init_done, .init_error(),
        .ddram_a(ddr3_addr), .ddram_ba(ddr3_ba), .ddram_ras_n(ddr3_ras_n), .ddram_cas_n(ddr3_cas_n),
        .ddram_we_n(ddr3_we_n), .ddram_cs_n(ddr3_cs_n), .ddram_dm(ddr3_dm), .ddram_dq(ddr3_dq),
        .ddram_dqs_p(ddr3_dqs_p), .ddram_dqs_n(ddr3_dqs_n), .ddram_clk_p(ddr3_ck_p), .ddram_clk_n(ddr3_ck_n),
        .ddram_cke(ddr3_cke), .ddram_odt(ddr3_odt), .ddram_reset_n(ddr3_reset_n),
        .user_port_native_0_cmd_valid(cmd_valid), .user_port_native_0_cmd_ready(cmd_ready),
        .user_port_native_0_cmd_we(cmd_we), .user_port_native_0_cmd_addr(cmd_addr),
        .user_port_native_0_wdata_valid(wd_valid), .user_port_native_0_wdata_ready(wd_ready),
        .user_port_native_0_wdata_we(wd_we), .user_port_native_0_wdata_data(wd_data),
        .user_port_native_0_rdata_valid(rd_valid), .user_port_native_0_rdata_ready(rd_ready),
        .user_port_native_0_rdata_data(rd_data),
        .wb_ctrl_adr(wb_adr), .wb_ctrl_dat_w(wb_dat_w), .wb_ctrl_dat_r(wb_dat_r), .wb_ctrl_sel(wb_sel),
        .wb_ctrl_cyc(wb_cyc), .wb_ctrl_stb(wb_stb), .wb_ctrl_we(wb_we), .wb_ctrl_ack(wb_ack),
        .wb_ctrl_err(), .wb_ctrl_cti(3'b000), .wb_ctrl_bte(2'b00)
    );
    litedram_line_adapter #(.SYNC(SYNC_CLK)) u_adapter (
        .clk(mem_clk), .rst(mem_rst),
        .req(mem_req), .we(mem_we), .line(mem_addr), .wdata(mem_wdata), .ack(mem_ack), .rdata(mem_rdata),
        .csr_req(dcsr_req), .csr_we(dcsr_we), .csr_addr(dcsr_addr), .csr_wdata(dcsr_wdata),
        .csr_ack(dcsr_ack), .csr_rdata(dcsr_rdata),
        .cmd_addr(a_cmd_addr), .cmd_valid(a_cmd_valid), .cmd_we(a_cmd_we), .cmd_ready(a_cmd_ready),
        .wdata_data(a_wd_data), .wdata_we(a_wd_we), .wdata_valid(a_wd_valid), .wdata_ready(a_wd_ready),
        .rdata_data(rd_data), .rdata_valid(a_rd_valid), .rdata_ready(),
        .wb_adr, .wb_dat_w, .wb_sel, .wb_cyc, .wb_stb, .wb_we, .wb_ack, .wb_dat_r
    );
    assign calib_done = init_done;    // set by the monitor when levelling has passed
  end endgenerate

  // ------------------------------------------------------------------ system clocks
  // (with SYNC_CLK nothing reads the MMCM and the tools remove it; it keeps its place and its
  // name here because the constraints and the re-clocking scripts find it by name)
  wire clk_sys, clk_sys_b, clk_mac, clk_fb, clk_sys_u, clk_mac_u, mmcm_locked, mmcm_locked_raw;
  assign clk_sys     = SYNC_CLK ? mem_clk : clk_sys_b;
  assign mmcm_locked = SYNC_CLK ? !mem_rst : mmcm_locked_raw;
  MMCME2_BASE #(
      .CLKIN1_PERIOD(LITEDRAM ? 10.000 : 5.000), .DIVCLK_DIVIDE(1),
      .CLKFBOUT_MULT_F(LITEDRAM ? 10.000 : 5.000),   // 1 GHz VCO from 100 or 200 MHz
      .CLKOUT0_DIVIDE_F(SYS_DIV), .CLKOUT1_DIVIDE(8)
  ) u_mmcm (
      .CLKIN1(mem_clk), .CLKFBIN(clk_fb), .CLKFBOUT(clk_fb), .CLKFBOUTB(),
      .CLKOUT0(clk_sys_u), .CLKOUT0B(), .CLKOUT1(clk_mac_u), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
      .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
      .LOCKED(mmcm_locked_raw), .PWRDWN(1'b0), .RST(mem_rst)
  );
  BUFG u_bufg_sys (.I(clk_sys_u), .O(clk_sys_b));
  BUFG u_bufg_mac (.I(clk_mac_u), .O(clk_mac));

  // reset and calibration status into the system clock
  (* ASYNC_REG = "TRUE" *) reg [3:0] rst_sync = 4'hf;
  (* ASYNC_REG = "TRUE" *) reg [1:0] calib_sync = 2'b00;
  always @(posedge clk_sys or negedge mmcm_locked)
    if (!mmcm_locked) rst_sync <= 4'hf;
    else              rst_sync <= {rst_sync[2:0], 1'b0};
  wire rst_sys   = rst_sync[3];
  always @(posedge clk_sys)
    if (rst_sys) calib_sync <= 2'b00;
    else         calib_sync <= {calib_sync[0], calib_done};
  wire ddr_ready = calib_sync[1];   // LED only when LITEDRAM: the core must run to get there

  // ------------------------------------------------------------------ Ethernet PHY and MAC
  wire [7:0]  rx_tdata, tx_tdata;
  wire        rx_tvalid, rx_tlast, rx_tuser, tx_tvalid, tx_tlast, tx_tready;
  wire [15:0] pcspma_status;

  wire eth_rx_clk, eth_rx_rst, eth_tx_clk, eth_tx_rst;
  wire [15:0] tx_pcs_frames;
  legend_sgmii #(.TX_IFG(8'(TX_IFG))) u_eth (
      .clk_int(clk_sys), .rst_int(rst_sys),
      .sgmii_rxp, .sgmii_rxn, .sgmii_txp, .sgmii_txn, .sgmii_refclk_p, .sgmii_refclk_n,
      .phy_reset_n(eth_rst_n),
      .tx_clk(eth_tx_clk), .tx_rst(eth_tx_rst),
      .tx_axis_tdata(tx_tdata), .tx_axis_tvalid(tx_tvalid), .tx_axis_tlast(tx_tlast), .tx_axis_tready(tx_tready),
      .tx_frames_out(tx_pcs_frames),
      .rx_clk(eth_rx_clk), .rx_rst(eth_rx_rst),
      .rx_axis_tdata(rx_tdata), .rx_axis_tvalid(rx_tvalid), .rx_axis_tlast(rx_tlast), .rx_axis_tuser(rx_tuser),
      .pcspma_status(pcspma_status)
  );

  // ------------------------------------------------------------------ the system
  wire [7:0]  soc_led;
  wire        mdio_o, mdio_oe, mdio_i;
  wire [15:0] fl_dq_i, fl_dq_o;
  wire        fl_dq_t, reconfig;
  // the core clock, measured against the memory controller's clock: the 200 MHz board clock
  // itself with the Xilinx interface, half of it with LiteDRAM
  // (on the controller's own clock that would measure the clock against itself: the board's
  // 200 MHz clock is the reference then)
  wire [31:0] clk_meas_hz;
  wire        freq_ref;
  generate if (SYNC_CLK) begin : g_fref
    BUFG u_bufg_ref (.I(clk_ref200), .O(freq_ref));
  end else begin : g_fmem
    assign freq_ref = mem_clk;
  end endgenerate
  legend_freq #(.REF_HZ((LITEDRAM && !SYNC_CLK) ? 100_000_000 : 200_000_000)) u_freq (
      .ref_clk(freq_ref), .ref_rst(mem_rst), .clk(clk_sys), .rst(rst_sys), .hz(clk_meas_hz));

  // ---- the SD card host: lowRISC's (sd_periph.sv), registers and buffer at 0x4000_8000, interrupt PLIC
  // source 4, its DMA on the SoC's device port into the cache (after the Ethernet MAC's). SDIO_SDDET does not
  // move on this board (the slot's switch has no common connection): a card is taken to be there.
  wire [7:0]   dcsr_be;
  wire [63:0]  dcsr_wdata64, sd_q, sd_x_wdata, sd_x_rdata;
  wire         sd_ack, sd_irq, sd_x_req, sd_x_we, sd_x_gnt, sd_x_rvalid;
  wire [29:0]  sd_x_addr;
  wire [7:0]   sd_x_be;
  generate if (SDCARD) begin : g_sd
    wire [3:0] sd_dat_o, sd_dat_i;
    wire       sd_clk_o, sd_clk_oe, sd_cmd_o, sd_cmd_oe, sd_cmd_i, sd_dat_oe;
    // The SD side on the board's 200 MHz clock where that is to hand (it is the frequency counter's reference
    // above, and unrelated to the system clock as far as the constraints go): the card's clock is then that
    // clock / 8 = 25 MHz, taken eight times a bit, where the system clock / 8 was 9.375 MHz. Else all on the
    // system clock as before.
    sd_periph #(.SD_NUM(SYNC_CLK ? 2000 : 1), .SD_DEN(SYNC_CLK ? CLK_HZ / 100_000 : 1), .FAST_N(8'd3),
                .BASE_MHZ(SYNC_CLK ? 8'd25 : 8'(CLK_HZ / 8_000_000)), .CAP_DLY(SYNC_CLK ? 2'd2 : 2'd0)) u_sd (
        .clk(clk_sys), .rst(rst_sys), .clk_sd(SYNC_CLK ? freq_ref : clk_sys),
        .req(soc_dcsr_req && sd_sel), .we(dcsr_we), .addr(dcsr_addr[12:1]), .be(dcsr_be), .wdata(dcsr_wdata64),
        .ack(sd_ack), .rdata(sd_q), .irq(sd_irq), .to_led(),
        .x_req(sd_x_req), .x_we(sd_x_we), .x_addr(sd_x_addr), .x_wdata(sd_x_wdata), .x_be(sd_x_be),
        .x_gnt(sd_x_gnt), .x_rvalid(sd_x_rvalid), .x_rdata(sd_x_rdata),
        .sd_clk_o(sd_clk_o), .sd_clk_oe(sd_clk_oe), .sd_cmd_o(sd_cmd_o), .sd_cmd_oe(sd_cmd_oe), .sd_cmd_i(sd_cmd_i),
        .sd_dat_o(sd_dat_o), .sd_dat_oe(sd_dat_oe), .sd_dat_i(sd_dat_i), .sd_detect(1'b0));
    OBUFT u_obuf_sdclk  (.O(sdio_clk), .I(sd_clk_o), .T(!sd_clk_oe));
    IOBUF u_iobuf_sdcmd (.IO(sdio_cmd), .I(sd_cmd_o), .T(!sd_cmd_oe), .O(sd_cmd_i));
    for (genvar si = 0; si < 4; si = si + 1) begin : g_sdd
      IOBUF u_iobuf (.IO(sdio_dat[si]), .I(sd_dat_o[si]), .T(!sd_dat_oe), .O(sd_dat_i[si]));
    end
  end else begin : g_nosd
    assign sd_ack = 1'b0; assign sd_q = 64'h0; assign sd_irq = 1'b0;
    assign sd_x_req = 1'b0; assign sd_x_we = 1'b0; assign sd_x_addr = 30'h0; assign sd_x_wdata = 64'h0; assign sd_x_be = 8'h0;
    assign sdio_clk = 1'b0;
  end endgenerate
  always @(posedge clk_sys) none_ack <= dcsr_none;
  // ---- the GPU, if the build has it: interrupt PLIC source 3, its memory traffic on the device port after the SD
  // card host's
  wire         gpu_ack, gpu_irq, x_req, x_we, x_gnt, x_rvalid;
  wire [29:0]  x_addr;
  wire [63:0]  x_wdata, x_rdata, gpu_q;
  wire [7:0]   x_be;
  assign sd_x_rdata = x_rdata;
  // the display's port: the processor's, and with a GPU also its way to the frame buffer
  wire [63:0]  vid_q;
  wire         vid_ack;
  wire         cpu_vid = soc_dcsr_req && vid_sel;
  wire         vp_req, vp_gpu, vp_ack, gfb_req, gfb_we, gfb_ack;
  wire [17:0]  gfb_addr;
  wire [511:0] gfb_wdata, vid_line, x_wline, x_rline;
  wire [63:0]  gfb_be, x_wbe;
  wire         x_wide;
`ifdef LEGEND_GPU
  generate if (GPU) begin : g_gpu
    gpu_periph #(.CLK_HZ(CLK_HZ), .IMEM({GPU_FW, ".imem.hex"}), .DMEM_B0({GPU_FW, ".dmem.b0.hex"}), .DMEM_B1({GPU_FW, ".dmem.b1.hex"}),
                 .DMEM_B2({GPU_FW, ".dmem.b2.hex"}), .DMEM_B3({GPU_FW, ".dmem.b3.hex"})) u_gpu (
        .clk(clk_sys), .rst(rst_sys),
        .req(soc_dcsr_req && gpu_sel), .we(dcsr_we), .addr(dcsr_addr_w[14:0]), .be(dcsr_be), .wdata(dcsr_wdata64),
        .ack(gpu_ack), .rdata(gpu_q), .irq(gpu_irq),
        .fb_req(gfb_req), .fb_we(gfb_we), .fb_addr(gfb_addr), .fb_be(gfb_be), .fb_wdata(gfb_wdata), .fb_ack(gfb_ack), .fb_rdata(vid_line),
        .sd_x_req, .sd_x_we, .sd_x_addr, .sd_x_wdata, .sd_x_be, .sd_x_gnt, .sd_x_rvalid,
        .x_req, .x_we, .x_addr, .x_wdata, .x_be, .x_gnt, .x_rvalid, .x_wide, .x_wline, .x_wbe, .x_rline);
    if (VIDEO) begin : g_fb
      gpu_fb_arb u_arb (.clk(clk_sys), .rst(rst_sys), .a_req(cpu_vid), .a_ack(vid_ack), .b_req(gfb_req), .b_ack(gfb_ack),
                        .req(vp_req), .sel_b(vp_gpu), .ack(vp_ack));
    end else begin : g_nofb                // no display: what is drawn on it goes nowhere
      assign vp_req = 1'b0; assign vp_gpu = 1'b0; assign vid_ack = 1'b0; assign gfb_ack = gfb_req;
    end
  end else
`else
  generate
`endif
  begin : g_nogpu
    assign gpu_ack = 1'b0; assign gpu_q = 64'h0; assign gpu_irq = 1'b0;
    assign x_req = sd_x_req; assign x_we = sd_x_we; assign x_addr = sd_x_addr; assign x_wdata = sd_x_wdata; assign x_be = sd_x_be;
    assign sd_x_gnt = x_gnt; assign sd_x_rvalid = x_rvalid;
    assign x_wide = 1'b0; assign x_wline = 512'h0; assign x_wbe = 64'h0;
    assign vp_req = cpu_vid; assign vp_gpu = 1'b0; assign vid_ack = vp_ack;
    assign gfb_req = 1'b0; assign gfb_we = 1'b0; assign gfb_addr = 18'h0; assign gfb_be = 64'h0; assign gfb_wdata = 512'h0; assign gfb_ack = 1'b0;
  end endgenerate
  // ---- the text display: lowRISC's fstore2 (video_periph.sv) on the ADV7511. Its address is fstore2's: the
  // text below, the registers and the font above. Its pixel clock is its own: 148.5 MHz (1920 x 1080 at 60 Hz)
  // from an MMCM on the board's 200 MHz clock (200 / 10 * 37.125 / 5), so the picture is the same whatever the
  // system clock. (Without that clock on a buffer -- a build that is not SYNC_CLK -- the pixel clock is the
  // system clock, and the display's registers want numbers for it.)
  wire         pix_clk, pix_rst;
  generate if (VIDEO && SYNC_CLK) begin : g_pix
    wire pix_u, pix_fb, pix_locked;
    MMCME2_BASE #(
        .CLKIN1_PERIOD(5.000), .DIVCLK_DIVIDE(PIX_DIVCLK), .CLKFBOUT_MULT_F(PIX_MULT), .CLKOUT0_DIVIDE_F(PIX_DIV)
    ) u_mmcm_pix (
        .CLKIN1(freq_ref), .CLKFBIN(pix_fb), .CLKFBOUT(pix_fb), .CLKFBOUTB(),
        .CLKOUT0(pix_u), .CLKOUT0B(), .CLKOUT1(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(),
        .CLKOUT3(), .CLKOUT3B(), .CLKOUT4(), .CLKOUT5(), .CLKOUT6(),
        .LOCKED(pix_locked), .PWRDWN(1'b0), .RST(1'b0)
    );
    BUFG u_bufg_pix (.I(pix_u), .O(pix_clk));
    wire pix_arst = !pix_locked || rst_sys;
    (* ASYNC_REG = "TRUE" *) reg [3:0] pix_rst_sync = 4'hf;
    always @(posedge pix_clk or posedge pix_arst)
      if (pix_arst) pix_rst_sync <= 4'hf;
      else          pix_rst_sync <= {pix_rst_sync[2:0], 1'b0};
    assign pix_rst = pix_rst_sync[3];
  end else begin : g_nopix
    assign pix_clk = clk_sys;
    assign pix_rst = rst_sys;
  end endgenerate
  generate if (VIDEO) begin : g_video
    wire scl_t, sda_t, sda_i;
    video_periph #(.PIX_HZ(SYNC_CLK ? PIX_HZ : CLK_HZ)) u_video (
        .clk(clk_sys), .rst(rst_sys), .pclk(pix_clk), .prst(pix_rst),
        .req(vp_req), .we(vp_gpu ? gfb_we : dcsr_we),
        .addr({dcsr_addr[13], dcsr_addr[13] ? dcsr_addr[10] : dcsr_addr[11], dcsr_addr[10:1]}), .fb(vp_gpu || fb_sel), .fb_addr(vp_gpu ? {gfb_addr, 3'b000} : {dcsr_addr_w[22], dcsr_addr_w[20:1]}),
        .be(dcsr_be), .wdata(dcsr_wdata64), .ack(vp_ack), .rdata(vid_q),
        .fb_wide(vp_gpu), .fb_wbe(gfb_be), .fb_wline(gfb_wdata), .fb_rline(vid_line),
        .m_cmd_valid(v_cmd_valid), .m_cmd_we(v_cmd_we), .m_cmd_addr(v_cmd_addr), .m_cmd_ready(v_cmd_ready),
        .m_wd_valid(v_wd_valid), .m_wd_data(v_wd_data), .m_wd_we(v_wd_we), .m_wd_ready(v_wd_ready),
        .m_rd_valid(v_rd_valid), .m_rd_data(v_rd_data), .m_cfg(v_cfg),
        .hdmi_d(HDMI_D), .hdmi_de(HDMI_DE), .hdmi_hsync(HDMI_HSYNC), .hdmi_vsync(HDMI_VSYNC), .hdmi_clk(HDMI_CLK),
        .scl_t(scl_t), .sda_t(sda_t), .sda_i(sda_i));
    IOBUF u_iobuf_scl (.IO(IIC_SCL_MAIN), .I(1'b0), .T(scl_t), .O());
    IOBUF u_iobuf_sda (.IO(IIC_SDA_MAIN), .I(1'b0), .T(sda_t), .O(sda_i));
    assign IIC_MUX_RESET_B = 1'b1;
  end else begin : g_novideo
    assign v_cmd_valid = 1'b0; assign v_cmd_we = 1'b0; assign v_cmd_addr = 24'h0; assign v_wd_valid = 1'b0; assign v_wd_data = 512'h0; assign v_wd_we = 64'h0; assign v_cfg = 8'h0;
    assign vp_ack = 1'b0; assign vid_q = 64'h0; assign vid_line = 512'h0;
    assign HDMI_D = 36'h0; assign HDMI_CLK = 1'b0; assign HDMI_DE = 1'b0; assign HDMI_HSYNC = 1'b0; assign HDMI_VSYNC = 1'b0;
    assign IIC_SCL_MAIN = 1'bz; assign IIC_SDA_MAIN = 1'bz; assign IIC_MUX_RESET_B = 1'b1;
  end endgenerate
  assign HDMI_SPDIF = 1'b0;
  wire         wide_sel = sd_sel || vid_sel || gpu_sel;
  wire [63:0]  wide_q   = gpu_sel ? gpu_q : vid_sel ? vid_q : sd_q;
  legend64_soc #(.DCSR_AW(25), .CLK_HZ(CLK_HZ), .BUILD_ID(BUILD_ID), .BOOT_HEX(BOOT_HEX),
                .CACHE_LINES_LOG2(CACHE_LINES_LOG2), .TLB_ENTRIES(TLB_ENTRIES),
                .UART_WAIT_MEASURED(1'b1), .MEM_SYNC(SYNC_CLK), .DUAL_ISSUE(DUAL_ISSUE),
                .LATE_ALU(LATE_ALU), .LINKED_MEM(LINKED_MEM), .RVV(RVV)
`ifdef LEGEND_BITMANIP
                // a legend64 that has the bit-manipulation and cryptography instructions (its legend64_bm.sv)
                , .BITMANIP(1'b1)
`elsif LEGEND_NO_BITMANIP
                , .BITMANIP(1'b0)
`endif
                ) u_soc (
      .clk(clk_sys), .rst(rst_sys), .ddr_ready(ddr_ready || LITEDRAM), .ddr_soft(LITEDRAM),
      .clk_meas_hz,
      .mem_req, .mem_we, .mem_addr, .mem_wdata, .mem_ack, .mem_rdata,
      .dcsr_req(soc_dcsr_req), .dcsr_we, .dcsr_addr(dcsr_addr_w), .dcsr_wdata,
      .dcsr_ack(dcsr_ack || sd_ack || vid_ack || gpu_ack || none_ack), .dcsr_rdata(wide_sel ? wide_q[31:0] : dcsr_none ? 32'h0 : dcsr_rdata),
      .dcsr_be, .dcsr_wdata64, .dcsr_wide(wide_sel), .dcsr_rdata_hi(wide_q[63:32]),
      .ext_irq(gpu_irq), .ext_irq2(sd_irq),
      .x_req, .x_we, .x_addr, .x_wdata, .x_be, .x_gnt, .x_rvalid, .x_rdata, .x_wide, .x_wline, .x_wbe, .x_rline,
      .uart_tx(UART_TX), .uart_rx(UART_RX), .led(soc_led), .dip(GPIO_DIP_SW), .btn(GPIO_SW),
      .mac_clk(eth_rx_clk), .mac_rst(eth_rx_rst), .mac_tx_clk(eth_tx_clk), .mac_tx_rst(eth_tx_rst), .tx_pcs_frames,
      .rx_tdata, .rx_tvalid, .rx_tlast, .rx_tuser, .tx_tdata, .tx_tvalid, .tx_tlast, .tx_tready,
      .pcs_status(pcspma_status),
      .mdc(phy_mdc), .mdio_o(mdio_o), .mdio_oe(mdio_oe), .mdio_i(mdio_i),
      .fl_addr(bpi_addr), .fl_dq_i, .fl_dq_o, .fl_dq_t, .fl_ce_n(bpi_ce_n), .fl_oe_n(bpi_oe_n),
      .fl_we_n(bpi_we_n), .fl_adv_n(bpi_adv_n), .reconfig
  );

  // (an explicit buffer: the open flow's synthesis does not make one from a tristate assignment)
  IOBUF u_iobuf_mdio (.IO(phy_mdio), .I(mdio_o), .T(!mdio_oe), .O(mdio_i));
  genvar gi;
  generate
    for (gi = 0; gi < 16; gi = gi + 1) begin : g_dq
      IOBUF u_iobuf (.IO(bpi_dq[gi]), .I(fl_dq_o[gi]), .T(fl_dq_t), .O(fl_dq_i[gi]));
    end
    if (RECONFIG) begin : g_reconfig
      legend_reconfig u_reconfig (.clk(clk_sys), .rst(rst_sys), .go(reconfig));
    end
  endgenerate

  // LED7 heartbeat on the system clock, LED6 memory calibrated, LED5 Ethernet link, 4:0 software.
  // The heartbeat is held at zero until the clock generator reports lock, so a flashing LED7 says
  // both that the clock runs and that the system reset has been released.
  reg [24:0] hb;
  always @(posedge clk_sys or negedge mmcm_locked)
    if (!mmcm_locked) hb <= 25'd0;
    else              hb <= hb + 1'b1;
  assign LED = {hb[24], ddr_ready, pcspma_status[0], soc_led[4:0]};
endmodule
