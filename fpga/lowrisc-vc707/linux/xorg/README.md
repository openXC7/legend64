# X with the Lumiere GPU

`legend_drv.c` is a display driver for the X server: X draws in a picture of the screen in ordinary, cached memory, and
the GPU's fill and copy unit does the larger fills and copies there and copies what has changed to the display's memory.
Text, small items and transparency are the processor's. `legend_gpu.c` is what it asks of the GPU, without X.

* To build: `make` (cross-compiled; the board's root file system needs `xserver-xorg-dev`, `libdrm-dev`). `legend_drv.so`
  goes to `/usr/lib/xorg/modules/drivers/`, `xorg-legend.conf` to `/etc/X11/`.
* To run: `startx -- -config xorg-legend.conf`. Without `-config`, X is as it was (fbdev). With `Option "Accel" "off"`, or
  where the GPU cannot be opened, the processor does everything.
* It needs the kernel driver of `../gpu` with its object for the display's memory (`DRM_GHCI_BO_SCREEN`), whose place is
  the second `reg` of the device tree's `gpu` node, or the module's argument `screen=0x40800000,0x1000000`.
* Tests: `gpu2d` (the GPU against the processor, without X), `xcheck.c` (a fixed random mixture of drawing, to a file to
  `cmp` between drivers, and against the display's memory), `xdrag.c` (a window moved and scrolled).

The copy unit loses pixels of copies narrower than 12, at some alignments (a fault of the hardware, found by `gpu2d`):
the driver leaves those to the processor. Copies over themselves are right upwards, and to the left in the same rows.

At 75 MHz (bitstream 0000E379), milliseconds:

| | fbdev | legend |
|---|---|---|
| fill 500 x 500 | 40.9 | 5.4 |
| scroll 500 x 500 | 25.4 | 11.3 |
| copy 500 x 500, window to window | 38.0 | 16.4 |
| copy 500 x 500, pixmap to window | 47.5 | 14.6 |
| ShmPutImage 500 x 500 | 47.3 | 26.6 |
| window of 800 x 600 moved 7 right, 3 down | 84 | 71 |
| the same up and to the left | 89 | 45 |
| the same in larger steps | 97 | 55 |
| the same scrolled by a line of text | 82 | 43 |
| smooth text, a letter | 0.059 | 0.058 |
| small windows moved (x11perf -move) | 0.97-2.0 | 1.1-2.1 |

(The x11perf rows, `-sync`, are from just before the bands for copies down and to the right; X does not wait for the
GPU to have shown each operation, as with fbdev's shadow it does not for the copy to the display.)
