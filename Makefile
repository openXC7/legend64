# SPDX-License-Identifier: Apache-2.0
# legend64 from source: the releases' files, and the software for the board. README.md, "Building the releases".
#
#   make prereq            what the targets need, found or not; and the submodules
#   make release-0.1.0     build/release/0.1.0:     legend64_vc707.bit, flash.img (100 MHz; Vivado 2020.1)
#   make release-0.2.0     build/release/0.2.0:     legend64_vc707_100mhz.bit, flash_100mhz.img (some five hours)
#   make release-0.3.0-gpu build/release/0.3.0-gpu: legend64_vc707_gpu_75mhz.bit (the GPU at 75 MHz, 1.5 hours)
#   make gpu90             build/release/gpu90:     legend64_vc707_gpu_90mhz.bit (the GPU at 90 MHz, about three hours)
#   make releases          the four
#   make kernel            build/linux/Image                      the kernel (fpga/lowrisc-vc707/linux/build-kernel.sh)
#   make kernel-gpu        build/linux-gpu/Image, modules/        the same with the GPU's driver as a module
#   make dtb dtb-gpu       linux/out/legend64-vc707.dtb           the device tree (linux/build-dtb.sh): SD, display,
#                                                                 vector and bit-manipulation; dtb-gpu: and the GPU
#   make opensbi           linux/out/fw_jump.bin                  the machine-mode firmware
#   make mesa              build/mesa/dest/opt/ghci-mesa          OpenGL through the GPU (linux/gpu/build-mesa.sh)
#   make xorg demo         build/xorg/legend_drv.so, build/demo/gldemo   the X driver and the OpenGL scenes
#
# Each release is built from its tag, checked out under its directory; gpu90 from this checkout. Rebuilt bitstreams
# differ from the released ones in the header's date and time.
LEGEND64_TOOLS ?= $(abspath $(shell git rev-parse --path-format=absolute --git-common-dir)/..)
VIVADO         ?= /opt/Xilinx/Vivado/2020.2/bin/vivado
VIVADO_2020_1  ?= /opt/Xilinx/Vivado/2020.1/bin/vivado
ROOT           ?= /srv/nfs/fable64
OUT            ?= $(CURDIR)/build
# a Lumiere checkout to use instead of fetching one (set to the pinned commit; a tree that is not a checkout is used as it is)
LUMIERE        ?=
export LEGEND64_TOOLS VIVADO VIVADO_2020_1 ROOT LUMIERE

BRD   := $(CURDIR)/fpga/lowrisc-vc707
LUMSRC = $(if $(LUMIERE),$(LUMIERE),$(OUT)/lumiere)
LUM_URL := https://github.com/awemorris/lumiere-gpu
LUM_REV := 8fc44338a34a23af5c723222feb85fbed680aa04

help:
	@sed -n '2,/^LEGEND64_TOOLS/{/^#/s/^# \{0,1\}//p}' Makefile

prereq: submodules
	@scripts/prereq.sh

submodules:
	git submodule update --init --recursive

release-0.1.0 release-0.2.0 release-0.3.0-gpu:
	scripts/release.sh $(@:release-%=%) $(OUT)/release/$(@:release-%=%)

gpu90:
	scripts/release.sh gpu90 $(OUT)/release/gpu90

releases: release-0.1.0 release-0.2.0 release-0.3.0-gpu gpu90

kernel:
	OUT=$(OUT)/linux $(BRD)/linux/build-kernel.sh

kernel-gpu: lumiere
	GPU=$(LUMSRC) OUT=$(OUT)/linux-gpu $(BRD)/linux/build-kernel.sh

dtb dtb-gpu:
	TOOLS_ROOT=$(LEGEND64_TOOLS)/tools/root VIDEO=lowrisc-fb SD=lowrisc RVV=1 ZB=1 $(if $(filter dtb-gpu,$@),GPU=1) linux/build-dtb.sh

opensbi:
	linux/build-opensbi.sh

# Lumiere at the commit these builds were made with
lumiere:
	@if [ -z "$(LUMIERE)" ] && [ ! -d $(OUT)/lumiere/.git ]; then git clone -q $(LUM_URL) $(OUT)/lumiere; fi
	@if [ -d $(LUMSRC)/.git ]; then [ "$$(git -C $(LUMSRC) rev-parse HEAD)" = $(LUM_REV) ] || git -C $(LUMSRC) checkout -q --detach $(LUM_REV); \
	  echo "Lumiere: $(LUMSRC) at $(LUM_REV)"; else echo "Lumiere: $(LUMSRC), not a git checkout: taken to be $(LUM_REV)"; fi

mesa: lumiere
	LUMIERE=$(LUMSRC) OUT=$(OUT)/mesa $(BRD)/linux/gpu/build-mesa.sh

# the X driver and the scenes take the GPU driver's ioctls from kernel-gpu's source
UAPI = $(OUT)/linux-gpu/src/linux-6.18.64/drivers/gpu/drm/ghci/include/uapi/drm
xorg: kernel-gpu
	@mkdir -p $(OUT)/xorg
	$(MAKE) -C $(BRD)/linux/xorg OUT=$(OUT)/xorg ROOT=$(ROOT) UAPI=$(UAPI)

demo: kernel-gpu
	@mkdir -p $(OUT)/demo
	$(MAKE) -C $(BRD)/linux/demo OUT=$(OUT)/demo ROOT=$(ROOT) UAPI=$(UAPI) $(OUT)/demo/gldemo

.PHONY: help prereq submodules release-0.1.0 release-0.2.0 release-0.3.0-gpu gpu90 releases kernel kernel-gpu dtb dtb-gpu opensbi lumiere mesa xorg demo
