# See LICENSE for license details.
ROOT ?= /srv/nfs/fable64
UAPI ?= ../../../../../kdrv/b/include/uapi/drm
CC = riscv64-linux-gnu-gcc --sysroot=$(ROOT)
CFLAGS = -O2 -ffast-math -Wall -Wno-unused-result -march=rv64gcv_zba_zbb -I$(UAPI) -I$(ROOT)/usr/include/libdrm
LIBS = -lEGL -lGLESv2 -lX11 -lXext -lm
OUT ?= .
$(OUT)/%: %.c show.c show.h ../xorg/legend_gpu.c ../xorg/legend_gpu.h
	$(CC) $(CFLAGS) -o $@ $< show.c ../xorg/legend_gpu.c $(LIBS)
