# See LICENSE for license details.
# The X driver and its test, cross-compiled against the board's root file system (which needs xserver-xorg-dev and libdrm-dev).
ROOT ?= /srv/nfs/fable64
UAPI ?= ../../../../../kdrv/b/include/uapi/drm
CC = riscv64-linux-gnu-gcc --sysroot=$(ROOT)
CFLAGS = -O2 -Wall -Wno-unused-function -march=rv64gc -fvisibility=hidden -I$(UAPI) -I$(ROOT)/usr/include/libdrm -I$(ROOT)/usr/include/xorg -I$(ROOT)/usr/include/pixman-1
OUT ?= .
all: $(OUT)/legend_drv.so $(OUT)/gpu2d
$(OUT)/legend_drv.so: legend_drv.c legend_gpu.c legend_gpu.h
	$(CC) $(CFLAGS) -fPIC -shared -o $@ legend_drv.c legend_gpu.c
$(OUT)/gpu2d: gpu2d.c legend_gpu.c legend_gpu.h
	$(CC) $(CFLAGS) -o $@ gpu2d.c legend_gpu.c
