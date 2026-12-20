# See LICENSE for license details.
# legend64 with lowRISC's SD host on the VC707.
#   make monitor    the boot monitor with this board's SD driver       -> build/boot.hex
#   make sim        the SD slot's simulation with a card model         -> build/sim/sd_tb (run from $(LEGEND64))
#   make sim-video  the text display's simulation on its own           -> build/sim-video/video_tb
#   make bitstream  Vivado: synthesis to bitstream                     -> build/out/chip_top.bit
#   make bitstream100  the same at 100 MHz, in the steps that met timing there (script/timing/, some five hours)
#                                                                      -> build/out100/chip_top.bit
#   make hdmi-test  a test card on HDMI and nothing else (hdmi_test/), a few minutes -> build/hdmi_test/hdmi_test.bit
#   make sim-hdmi-test  its simulation: the frame's timing, and every pixel against the card
# LEGEND64: the legend64 checkout, by default the one this directory is in (fpga/lowrisc-vc707);
# LEGEND64_TOOLS: the checkout that has tools/ (the RISC-V toolchain, Verilator): by default its main
# worktree, since a worktree has no tools/.
LEGEND64       ?= $(abspath ../..)
LEGEND64_TOOLS ?= $(abspath $(shell git -C $(LEGEND64) rev-parse --path-format=absolute --git-common-dir)/..)
# the DDR3 controller: a LiteDRAM core generated for the clock (legend64's fpga/litedram), and the clock
LITEDRAM ?= $(LEGEND64_TOOLS)/fpga/litedram/build75
PERIOD   ?= 13.333
CLK_HZ   ?= 75000000
BUILD_ID ?= 00003027
DUAL     ?= 1
# the vector extension in the core (legend64's rtl/legend64_vec.sv)
RVV      ?= 1
# 1: the core on the memory controller's clock; CORE: legend64 or wally
SYNC     ?= 1
# the cache: 2**CACHE_LOG2 lines of 64 bytes (14: 1 MiB; 10: 64 KiB)
CACHE_LOG2 ?= 14
# 1: the bit-manipulation and cryptography instructions (a LEGEND64 checkout with rtl/legend64_bm.sv)
BM       ?= 0
# the HDMI pixel clock, 200 MHz / divclk * mult / div and what that is in Hz: "10 37.125 5.000 148500000" if empty
PIX      ?=
CORE     ?= legend64
VIVADO   ?= /opt/Xilinx/Vivado/2020.2/bin/vivado
ETH      ?= $(LEGEND64_TOOLS)/third_party/synthgui/projects/vc707_ethmin-src
here := $(abspath .)
OUT  ?= $(here)/build

monitor:
	@mkdir -p $(OUT)
	rm -f $(OUT)/boot.hex
	$(MAKE) -C $(LEGEND64)/fpga/sw OUT=$(OUT) ROOT=$(LEGEND64_TOOLS) LD=$(LITEDRAM) SD_DEFS="-DLOWRISC_SD -DLOWRISC_HID -I$(here)/sw" $(OUT)/boot.hex

sim:
	LEGEND64=$(LEGEND64) LEGEND64_TOOLS=$(LEGEND64_TOOLS) tb/build.sh $(OUT)/sim -GDUAL_ISSUE=$(DUAL)

sim-video:
	tb/build_video.sh $(OUT)/sim-video

bitstream: monitor
	@mkdir -p $(OUT)/out
	cd $(LEGEND64) && LEGEND_ETH=$(ETH) LEGEND_LITEDRAM=$(LITEDRAM) LEGEND_BOOT_HEX=$(OUT)/boot.hex LEGEND_DUAL=$(DUAL) LEGEND_RVV=$(RVV) LEGEND_CORE=$(CORE) CVW=$(CVW) LEGEND_BM=$(BM) LEGEND_PIX="$(PIX)" \
	  $(VIVADO) -mode batch -nojournal -log $(OUT)/out/vivado.log -source $(here)/script/build.tcl \
	  -tclargs $(LEGEND64) $(OUT)/out $(PERIOD) $(CLK_HZ) $(BUILD_ID) litedram $(CACHE_LOG2) 8 8 12 $(SYNC) > $(OUT)/out/vivado.out 2>&1
	@grep -a "STAGE" $(OUT)/out/vivado.out | grep -v puts

# 100 MHz: the monitor and the memory controller for that clock, then script/timing/close100.sh
bitstream100:
	$(MAKE) monitor OUT=$(OUT)/mon100 LITEDRAM=$(LEGEND64)/fpga/litedram/build100
	LEGEND_ETH=$(ETH) LEGEND_LITEDRAM=$(LEGEND64)/fpga/litedram/build100 LEGEND_BOOT_HEX=$(OUT)/mon100/boot.hex \
	  VIVADO=$(VIVADO) script/timing/close100.sh $(LEGEND64) $(OUT)/out100 $(if $(filter-out 00003027,$(BUILD_ID)),$(BUILD_ID),0000E005)

hdmi-test:
	@mkdir -p $(OUT)/hdmi_test
	python3 hdmi_test/mkcard.py $(OUT)/hdmi_test
	cd $(OUT)/hdmi_test && $(VIVADO) -mode batch -nojournal -log $(OUT)/hdmi_test/vivado.log -source $(here)/hdmi_test/build.tcl \
	  -tclargs $(OUT)/hdmi_test 8 > $(OUT)/hdmi_test/vivado.out 2>&1
	@grep -a "STAGE" $(OUT)/hdmi_test/vivado.out | grep -v puts

sim-hdmi-test:
	LEGEND64_TOOLS=$(LEGEND64_TOOLS) hdmi_test/sim.sh $(OUT)/sim-hdmi-test

# Wally (openhwgroup/cvw, CVW=<checkout>) in legend64's place. The core on its own clock (1000 / WALLY_DIV MHz
# from the 100 MHz LiteDRAM controller), single issue, no vector unit. WALLY_SET: changes to its rv64gc
# configuration (wally/mkconfig.sh); WALLY_NAME: the build's directory under build/.
#   make wally-bitstream                                  rv64gc as it is, 25 MHz
#   make wally-bitstream WALLY_NAME=wally_lean WALLY_SET="$(WALLY_LEAN)" WALLY_DIV=15.0 WALLY_HZ=66666667 WALLY_ID=0000a002
CVW        ?= $(HOME)/cvw
WALLY_DIV  ?= 40.0
WALLY_HZ   ?= 25000000
WALLY_ID   ?= 0000a001
WALLY_NAME ?= wally
WALLY_SET  ?=
# 8-entry TLBs, no PMP, no hardware A/D update, Sv39 only, a divider of one bit a cycle, no scalar crypto,
# direct-mapped 4 KiB caches, a radix-2 FP divider, misaligned accesses trap: 65.7 MHz for the core alone
WALLY_LEAN := ITLB_ENTRIES=32'd8 DTLB_ENTRIES=32'd8 PMP_ENTRIES=32'd0 SVADU_SUPPORTED=0 SV48_SUPPORTED=0 SV57_SUPPORTED=0 \
  IDIV_BITSPERCYCLE=32'd1 ZBKB_SUPPORTED=0 ZBKC_SUPPORTED=0 ZBKX_SUPPORTED=0 ZKND_SUPPORTED=0 ZKNE_SUPPORTED=0 ZKNH_SUPPORTED=0 \
  RADIX=32'd2 DIVCOPIES=32'd1 DCACHE_NUMWAYS=32'd1 ICACHE_NUMWAYS=32'd1 ZICCLSM_SUPPORTED=0
wally-bitstream:
	WALLY_SET="$(WALLY_SET)" wally/mkconfig.sh $(CVW) $(OUT)/$(WALLY_NAME)/config
	WALLY_CONFIG=$(OUT)/$(WALLY_NAME)/config $(MAKE) bitstream OUT=$(OUT)/$(WALLY_NAME) LITEDRAM=$(LEGEND64_TOOLS)/fpga/litedram/build \
	  PERIOD=$(WALLY_DIV) CLK_HZ=$(WALLY_HZ) BUILD_ID=$(WALLY_ID) DUAL=0 RVV=0 SYNC=0 CORE=wally

.PHONY: wally-bitstream monitor sim sim-video bitstream hdmi-test sim-hdmi-test
