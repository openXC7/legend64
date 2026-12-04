# See LICENSE for license details.
# legend64 with lowRISC's SD host on the VC707.
#   make monitor    the boot monitor with this board's SD driver       -> build/boot.hex
#   make sim        the SD slot's simulation with a card model         -> build/sim/sd_tb (run from $(LEGEND64))
#   make sim-video  the text display's simulation on its own           -> build/sim-video/video_tb
#   make bitstream  Vivado: synthesis to bitstream                     -> build/out/chip_top.bit
#   make hdmi-test  a test card on HDMI and nothing else (hdmi_test/), a few minutes -> build/hdmi_test/hdmi_test.bit
#   make sim-hdmi-test  its simulation: the frame's timing, and every pixel against the card
# LEGEND64: the legend64 checkout (its dual-issue branch, with the register port's memory form);
# LEGEND64_TOOLS: the checkout that has tools/ (the RISC-V toolchain, Verilator) if that is another one.
LEGEND64       ?= $(HOME)/riscv/build/dual-issue
LEGEND64_TOOLS ?= $(HOME)/riscv
# the DDR3 controller: a LiteDRAM core generated for the clock (legend64's fpga/litedram), and the clock
LITEDRAM ?= $(LEGEND64_TOOLS)/fpga/litedram/build75
PERIOD   ?= 13.333
CLK_HZ   ?= 75000000
BUILD_ID ?= 00003027
DUAL     ?= 1
# the vector extension in the core (legend64's rtl/legend64_vec.sv)
RVV      ?= 1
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
	cd $(LEGEND64) && LEGEND_ETH=$(ETH) LEGEND_LITEDRAM=$(LITEDRAM) LEGEND_BOOT_HEX=$(OUT)/boot.hex LEGEND_DUAL=$(DUAL) LEGEND_RVV=$(RVV) \
	  $(VIVADO) -mode batch -nojournal -log $(OUT)/out/vivado.log -source $(here)/script/build.tcl \
	  -tclargs $(LEGEND64) $(OUT)/out $(PERIOD) $(CLK_HZ) $(BUILD_ID) litedram 14 8 8 12 1 > $(OUT)/out/vivado.out 2>&1
	@grep -a "STAGE" $(OUT)/out/vivado.out | grep -v puts

hdmi-test:
	@mkdir -p $(OUT)/hdmi_test
	python3 hdmi_test/mkcard.py $(OUT)/hdmi_test
	cd $(OUT)/hdmi_test && $(VIVADO) -mode batch -nojournal -log $(OUT)/hdmi_test/vivado.log -source $(here)/hdmi_test/build.tcl \
	  -tclargs $(OUT)/hdmi_test 8 > $(OUT)/hdmi_test/vivado.out 2>&1
	@grep -a "STAGE" $(OUT)/hdmi_test/vivado.out | grep -v puts

sim-hdmi-test:
	LEGEND64_TOOLS=$(LEGEND64_TOOLS) hdmi_test/sim.sh $(OUT)/sim-hdmi-test

.PHONY: monitor sim sim-video bitstream hdmi-test sim-hdmi-test
