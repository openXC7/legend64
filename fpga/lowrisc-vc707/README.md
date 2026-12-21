# legend64 on the VC707, with lowRISC's SD host and text display

The lowRISC system for the Xilinx VC707 with the legend64 core in the place of Rocket. What the board
needs is taken from legend64's own VC707 system (its repository, branch `dual-issue`): the core and its
cache, 1 GiB of DDR3 through a LiteDRAM controller (the Xilinx memory interface did not calibrate with
it), SGMII Ethernet, the 16550 UART, the configuration flash, the boot monitor, OpenSBI and mainline
Linux. From lowRISC's repository (lowrisc-chip, with this directory's history from lowrisc-fpga's
`board/vc707`) comes the SD card: `sd_top` (lowrisc-chip's `src/main/verilog`), in `src/sd_periph.sv`,
which is the SD section of `periph_soc.sv` on legend64's register port; and its text display, `fstore2`, in
`src/video_periph.sv`, on the board's HDMI connector.

It lives in legend64's repository as `fpga/lowrisc-vc707`, and builds against the checkout it is in:
`make` here needs no `LEGEND64`. What it took from outside `board/vc707` is here too: `src/sd_defines.h`
(OpenCores, LGPL 2.1), and lowRISC's licences, `LICENSE.Cambridge` (Apache 2.0) and `LICENSE.Berkeley`
(BSD), which the files that say "See LICENSE" mean.

| | |
|---|---|
| `src/chip_top.sv` | the top level (from legend64's `fpga/rtl/legend64_vc707.sv`) |
| `src/sd_periph.sv` | registers, the 4 KiB buffer and the SD clock round `sd_top` |
| `src/sd_data_serial_host.sv` | `src/main/verilog`'s, with three changes made for this board (below) |
| `src/video_periph.sv` | lowRISC's text display on the register port, and its picture on HDMI |
| `src/fstore2.v`, `src/font.vh` | `src/main/verilog`'s display, changed for a digital output (below), and its font |
| `src/fb_ddr.sv`, `src/ddr_share.sv` | the display's graphics: a frame buffer of 1920 x 1080 pixels of 32 bits in the main memory, and the memory controller's port shared with the cache |
| `src/fb_ram.sv` | the graphics' block memory of bitstream 00003023 (1920 x 1080 bytes, two clocks): not built now |
| `hdmi_test/` | a test card on HDMI and nothing else, built in a few minutes: `make hdmi-test` |
| `src/hdmi_adv7511.sv` | the HDMI transmitter's side, from the z86 PC's VC707 board |
| `constraint/sd.xdc` | the SD clock; the pins are in legend64's `fpga/legend64_vc707.xdc` |
| `constraint/hdmi.xdc` | the HDMI transmitter's pins and the I2C bus |
| `script/build.tcl`, `Makefile` | Vivado 2020.2: `make bitstream` |
| `sw/lowrisc_sd.h` | the boot monitor's driver: its `c` reports the slot and reads the card |
| `src/sdhci_regs.sv`, `sw/lowrisc_sdhci.h` | the SD Host Controller standard's registers in front of the host, and their test (simulation) |
| `linux/sdhci-lowrisc.c` | Linux 6.18: the glue for `sdhci` on those registers |
| `sw/lowrisc_hid.h` | the boot monitor's output on the display |
| `tb/` | simulation with a card model: `make sim`; the display on its own: `make sim-video` |
| `linux/lowrisc_sd.c` | lowRISC's Linux driver brought to mainline 6.18 for this system |
| `linux/lowrisc_con.c`, `linux/lowrisc_fb.c` | Linux 6.18: the console on the display's text; the frame buffer of its graphics |
| `linux/build-kernel.sh` | the kernel with these drivers and legend64's Ethernet, from mainline 6.18.64, `lowrisc-vc707-kernel.patch` (their Kconfig and Makefile lines) and `lowrisc-vc707_defconfig` -> `build/linux/Image` |
| `linux/fbtest.c` | a test picture and a moving one on `/dev/fb0` (a byte a pixel: bitstreams to 00003023) |
| `linux/vplasma.c` | a plasma on `/dev/fb0` drawn by a C loop and by the vector extension in turn (a byte a pixel likewise) |
| `linux/fbload.c` | a load on the memory or the frame buffer, with the frame buffer's counts of late scan lines and changed frames before and after |
| `linux/showpic.c`, `script/mkpic.py` | a picture on `/dev/fb0`, and the file it shows made from a PNG or JPEG |
| `linux/slideshow.c`, `script/mkslides.py` | pictures in turn on `/dev/fb0` with their captions, and the slides made from a web gallery's page |

Memory map: the SD host's registers are doublewords at `0x4000_8000` (the register numbers of
lowRISC's drivers), its buffer is at `0x4000_c000`, its interrupt is PLIC source 4. The display's text is at
`0x4000_4000` (16 KiB), its registers and palette at `0x4000_e000`, its font at `0x4000_f000`, and the frame buffer of its graphics at
`0x4080_0000` (8 MiB): the register port is 16 MiB here (`DCSR_AW` of `legend64_soc` is 24; what is not one of these is
answered and ignored). Everything else is legend64's map.

DMA: with register 10 set to the data's address in main memory (a multiple of 8, bit 0 set), 512-byte blocks
go between the card and main memory (legend64's device port into the cache, which the Ethernet MAC shares)
by way of the host's buffer, used as a ring of eight blocks. A block is begun on the card's lines only when
it can be finished without the memory, and the SD clock is never stopped (the card needs it for its own
work): a block to be written is all in the ring before its start bit, the controller waiting with the lines
idle until then; a read is ended between blocks if the ring has no room for the next, the blocks done are
in register 10, and the driver stops the card and asks for the rest again. `src/sd_top.sv` is a copy of
lowRISC's with one input more for this. The monitor and the Linux driver both use it; the
buffer remains for the monitor's first reads and for data that is not 512-byte blocks on an eight-byte boundary.

Starting from the card: after its self-test the monitor looks in the card's first FAT partition (FAT16 or
FAT32) for the directory `LEGEND64` with `FW_JUMP.BIN` (OpenSBI), `IMAGE` (the kernel) and `LEGEND64.DTB` (the
device tree), loads them where the network boot would and starts them if the kernel and the device tree look
like what they should be; else it goes on to the network. `s` at the prompt does the same by hand.
The partition must be the first primary partition of the card's MBR with a FAT type (64 MB is plenty), with
512-byte sectors; FAT12, GPT and logical partitions are not looked at, and no initial RAM disk is loaded, so
the kernel needs its drivers built in and `root=` in the device tree's command line.
`tb/mkfatimg.py` makes a card image for the simulation (`sd_tb +sdboot +sdimg=<image>`).

What differs from `periph_soc.sv`:

* The SD clock is the system clock divided (as `sd_clock_divider`; once on it is never stopped), and it is not a clock inside the FPGA: the host runs on the system clock with enables at the SD clock's edges, so no divided clock is routed across the fabric to a clock buffer (`src/` has copies of `sd_top`, both engines and the CRCs changed for this), not a clock
  generator reprogrammed by the driver. Register 1 is the divider: SD clock = clk / (2 (n + 1)).
* The card's lines come in through flip-flops on the system clock and what is taken at each rising edge of
  the SD clock is the majority of three successive samples. With the level shifter's delay this limits the
  card's clock to about an eighth of the system clock. (The vote made no measurable difference to the fault
  below; it costs nothing and stays.)
* The data lines are driven high while command 0 is sent. The slot is behind an auto-direction level
  shifter (TXB0108) that keeps whatever level its lines last had; a card that sees DAT3 low at command 0
  goes to SPI mode and answers nothing afterwards.
* The slot's detect switch has no common connection on this board (SDIO_SDDET never moves): a card is
  taken to be present.

`sd_data_serial_host.sv` here has three changes to the one in `src/main/verilog`. Two were made for this
board in an earlier design: a transfer goes on from one block to the next (block count), and the card's
acknowledgement of a written block is only looked for once the host's own last bits have come back
through the pads (they arrive late, and a CRC ending in zeros looked like the acknowledgement). The third:
the engine begins a transfer only on a start request that it has seen absent first.

That third change cures writes that the card refused (command 24 or 25 timing out on its data, command 12
timing out after it, the filesystem going read-only). The start request is a level held by the command
engine until the driver clears it. The driver, finishing a request, let the data engine out of reset while
the level of the write just done was still there; the engine began the same block again and was cut off by
the next request's reset a few clocks later, having driven the start of a block onto the data lines. The
level shifter kept DAT0 low from then on, the card saw a start bit with nothing after it, and the next write
was refused. It was neither noise nor the cards. The Linux driver is corrected as well (it clears the start
request and waits for the command engine before releasing the data engine); either correction alone
cures it.

Measured on the board at 75 MHz with a 9.375 MHz card clock: before, 6 to 22 of 24 eight-megabyte fills had
a refused write; after, none in six such runs, in 96 to 144 MB of mixed multi-block and single-block writes
read back, and in 300 MB with 300 synced files under Debian. Reads were about 4 MB/s and writes about
2.5 MB/s. Two cards run Debian 13 from the slot, started by the monitor without help: a 32 GB SanDisk
(SL32G) and an 8 GB SanDisk (SS08G) that had been put aside as faulty while the host was. A third card
does not get through initialisation ("invalid bus width") and is not used.

Debian onto a card: the Debian installer's network-boot initial RAM disk for riscv64 is started with this
system's kernel and a device tree through the monitor's network loader, and installs to `/dev/mmcblk0` as
on any machine. Make the first partition a small FAT one. The installer says that no kernel modules were
found (answer yes: the kernel has what it needs built in) and that it installs no boot loader; afterwards
copy `fw_jump.bin`, `Image` and `legend64.dtb` (its command line with `root=` for the installed root
partition) into `legend64/` on the FAT partition. Debian's own kernel in `/boot` is not used.

## The standard host controller's registers

`src/sdhci_regs.sv` puts the SD Host Controller standard's register set (version 3.00) in front of the same
host, at byte 0x100 of its range (`0x4000_8100`), for a standard driver such as Linux's `sdhci`. It holds the
standard's registers and sends each command the way this board's own drivers do through the registers above,
whose place its outputs take while it is in use (any write to it gives it the host; a write to register 6
gives the host back, so the boot monitor and `lowrisc_sd.c` work as before on the same bitstream). The engines
are untouched. It says of itself: base clock 9 MHz (the system clock / 8, the fastest this host's way of
taking the card's lines allows; the standard's divider divides that), SDMA, 3.3 V, a card always present (the
slot's switch does not work on this board).

What it has is what Linux's `sdhci` uses with such a host:

* all data by SDMA through `sd_periph`'s mover, the short blocks too (the SCR's 8 bytes, the 64 of the SD
  status and the switch status): Linux takes every transfer through one buffer of its own when a host has
  SDMA and no ADMA2;
* a read never ends short: while the standard's registers have the host, the card's clock is held when the
  ring has room only for the block now arriving, as the standard has a host do (the board's own registers
  still end the read there and say how far it got);
* the reset bits read as set until the engines are through their own reset.

It has no buffer data port (data without DMA), no Auto CMD12 or CMD23 and no ADMA2; Linux sends CMD23 and
CMD12 itself. `linux/sdhci-lowrisc.c` is the glue (`"lowrisc,sdhci"`; it refuses the slot if DMA cannot be
had, there being no other way for data), and legend64's `SD=lowrisc-sdhci linux/build-dtb.sh` gives the node
in place of `lowrisc-mmc`'s.

Tried in the simulation:

* `make sim`, the monitor's `C` (`sw/lowrisc_sdhci.h`): reset, clock, the card brought up from CMD0, its CID
  as the board's registers read it, SCR and SD status, 4 blocks read, 1 and 12 written and read back (the 12
  with CMD23), the interrupt, a command without an answer timed out and the reset after it. With
  `+sdslowstd=400` the memory port is slow enough for the clock to be held in the 12-block read.
* `sd_tb +sdlinux +sdimg=<image>` with an image from `tb/mkfatimg.py ... --kernel=<Image> --init=<program>`:
  the monitor starts Linux 6.18 from the card model, `sdhci` finds the card ("new SDHC card", `mmcblk0: p1`),
  the FAT partition is mounted as root and `tb/sdlinux_init.c` as `/sbin/init` reads a megabyte of the
  kernel's file (the checksum is the file's), writes 256 KiB, and reads it back from the card: right, and on
  the card's image afterwards. 18848 blocks read and 518 written, no CRC error; 237 million cycles, 18 minutes.

Bitstream 00003020 has it (75 MHz, worst slack +0.236 ns, hold +0.048 ns; `sdhci_regs` is 813 LUTs).

On the board (3 December 2026, the 8 GB card): 00003020 starts Debian from the card through the board's own
registers as before, and, given the kernel with `sdhci-lowrisc.c` and the `lowrisc,sdhci` node, through the
standard ones ("SDHCI controller on 40008100.mmc using DMA", "new SDHC card at address aaaa"). 32 MiB read
past the page cache at 4.2 MB/s (lowRISC's driver: 4.1), 16 MiB written at 2.7 MB/s, a 16 MiB file of random
bytes written twice and read back from the card with the same MD5. No faster, then: the card's clock is the
same 9.375 MHz.

## The card's clock on the board's 200 MHz

From bitstream 00003021 the SD side of `sd_periph.sv` (the clock divider, the sampling of the card's lines, the
engines of `sd_top` and their port of the buffer) is on its own clock, `clk_sd`: the board's 200 MHz, which
was already on a clock buffer as the frequency counter's reference and which the constraints already hold
unrelated to the system clock. No MMCM was added. The card's clock is that clock divided, at its fastest by 8:
25 MHz, taken eight times a bit as before, where the system clock / 8 was 9.375 MHz. The registers, the DMA
mover and the standard register set stay on the system clock. Between the two:

* a register on its way to the SD side is taken when it has stood the same for two cycles of `clk_sd`
  (`sd_cfg_sync`), so it arrives whole; a command's registers are written before it is started, as ever;
* status, answer and counts come back through two flip-flops, the two "finished" bits through two more, so
  that what finished with them is there when they are seen;
* "a block received", "a block begun" and "an SD clock has begun" are flip-flops that turn over.

Register 1 still means a divider of the system clock (the host works out the divider of `clk_sd` that gives
that clock or the next slower: lowRISC's driver and the monitor run the card at 9 MHz as before); with bit 8
set it is the divider of `clk_sd` itself. The standard registers say a base clock of 25 MHz, and Linux's
`sdhci` takes it. Register 12 (two bits, read at 28) is the number of cycles of `clk_sd` after the SD clock's
rising edge at which the card's lines are kept, 2 as built: at 25 MHz the bit's way out through the level
shifter and back is a good part of an SD clock.

75 MHz and 200 MHz both met (worst slack +0.332 ns and +0.433 ns, hold +0.059 ns). In the simulation the SD
side's clock is 8/3 of the system clock and a little off, so that the two slide past each other (`+sdsame`:
one clock): the monitor's tests and Linux started from the card pass as above.

## The text display on HDMI

lowRISC's display (`fstore2`: 128 columns of 16-bit cells, a character with its colour and its background's
from a palette of sixteen, a cursor, a font that can be written) makes its picture on the system clock, and
`hdmi_adv7511.sv` gives it to the board's ADV7511 with that clock as the pixel clock, 8 bits a colour. The
transmitter is set up over the board's I2C bus (the switch at 0x74, channel 5, then the ADV7511 at 0x39), the
set-up sent again about once a second so that a monitor plugged in later comes up too. This part is the z86
PC's (`boards/vc707/rtl/z86_vc707_hdmi.sv` there, where it carries the PC's VGA at 25 MHz), unchanged but for
its flip-flops being asked into the pads.

To bitstream 00003021 the pixel clock was the system clock (from 00003023 it is its own: the section after
next). At 75 MHz the clock is that of VESA's 1024 x 768 at 70 Hz (1328 x 806 in all, both syncs low), and the display
leaves reset set for it: 128 columns by 32 rows of 8 x 24 cells (each row of the font on two lines), with its
font, its palette and a screen of spaces, so there is a picture without software. The boot monitor shows on it
what it sends to the UART (`-DLOWRISC_HID`, `sw/lowrisc_hid.h`). For another system clock the timing
registers want other numbers (a build at 65 MHz would have the 60 Hz mode's clock).

| Address | |
|---|---|
| `0x4000_4000` | the text: cell (row, column) is the 16 bits at `2 * (128 * row + column)`: character, colour `<< 8`, background `<< 12` |
| `0x4000_e000 + 8 n` | register n: 1 cursor's row of the font, 2 cursor column, 3 cursor row, 4 and 5 horizontal sync from pixel to pixel, 6 line length - 2, 7 and 9 vertical sync from the end of line to the end of line, 8 lines in a frame - 2, 11 and 12 picture from line to line, 13 and 14 from pixel to pixel, 15 pixels in a cell - 1, 16 rows in a cell - 1, 17 clocks in a pixel - 1, 18 bit 0 and bit 1 horizontal and vertical sync low when active, bit 2 a font row on one line and not two; 32 to 47 the palette, `0xRRGGBB` |
| `0x4000_f000` | the font, written a byte at a time: 16 rows for each of 128 characters, the leftmost pixel in bit 7 |
| `0x4000_e000` | register 0 bit 0 shows the graphics in place of the text |
| `0x4080_0000` | the graphics' frame buffer: the pixel at (x, y) is the 32 bits at `4 * (1920 y + x)`, `0x00RRGGBB` (to 00003021: a byte of 256 colours at `0x4010_0000 + 1024 y + x`) |

What differs from `src/main/verilog/fstore2.v` is in the head of `src/fstore2.v`: one clock, a data enable,
syncs of the standard's lengths and polarity (registers 9 and 18 are new), the picture, the syncs and the
colours leaving together, inferred memories, and the font lowRISC's software loads (`bare_metal/driver/hid.c`)
already in the font memory (`script/mkfont.py`). The keyboard of `periph_soc.sv` is not here: the board has no
PS/2 socket.

Graphics, after the frame buffer of lowRISC's later systems (lowrisc-chip's branch `ariane-v0.7`, where it was
640 x 480 within the text's picture), as it was to bitstream 00003021: with register 0 bit 0 set the picture is a frame buffer of 1024 x 768
bytes, each one of 256 colours, in block memory (`fb_ram.sv`, 192 of the device's 1030 blocks); the text and
its registers are kept meanwhile. The monitor's `v` reads and writes it with accesses of every size and shows
a picture of the 256 colours for four seconds.

Linux (6.18; both drivers are built in, and a device tree has one or the other, since they share the display's
registers; `console=tty0` beside the serial console puts the kernel's messages on the screen):

* `linux/lowrisc_con.c`, `compatible = "lowrisc-vga"` (`VIDEO=lowrisc` to legend64's `linux/build-dtb.sh`): the
  virtual terminal on the display's text, 128 x 32 (120 x 45 from 00003023), in the PC's sixteen colours. From lowRISC's `lowrisc-con.c`.
* `linux/lowrisc_fb.c`, `compatible = "lowrisc-fb"` (`VIDEO=lowrisc-fb`): the frame buffer, with the kernel's
  frame buffer console on it (128 x 48; 192 x 60 from 00003025) and `/dev/fb0` for programs to map. After lowRISC's `lowrisc_fb.c`.

The SD host's node must end before the display's registers (`reg` of 0x5000 bytes at `0x4000_8000`): with the
whole 32 KiB it once had, the kernel gives the registers to one driver and refuses the other, and there is no
root device.

Tried on the board (bitstream 00003018, 75 MHz, timing met with 0.157 ns to spare; a monitor on the HDMI
connector at 1024 x 768, 70 Hz): the monitor's text, Linux's text console, the frame buffer console, and
`fbtest` drawing through `/dev/fb0` (the whole screen cleared a byte at a time in 110 ms). Debian 13's own
X server runs on it (`xserver-xorg-video-fbdev`, depth 8, PseudoColor; `twm`, `xterm`, `xclock`), with nothing
of its own built: only this in `/etc/X11/xorg.conf.d`, and `xinit` on a free virtual terminal:

    Section "ServerFlags"
        Option "AutoAddDevices" "false"
    EndSection
    Section "Module"
        Disable "glx"
    EndSection
    Section "Device"
        Identifier "lowRISC"
        Driver     "fbdev"
        Option     "fbdev" "/dev/fb0"
    EndSection
    Section "Screen"
        Identifier "Screen0"
        Device     "lowRISC"
        DefaultDepth 8
        SubSection "Display"
            Depth  8
            Visual "PseudoColor"
        EndSubSection
    EndSection

There is no keyboard or mouse yet: lowRISC's were on Bluetooth, through a second UART, and that is to come.
A program built on another machine may want a C library made for RV64GC, or none (`fbtest.c` has none): the
cross library of a recent distribution uses instructions this core does not have.

## The vector extension

`make bitstream` builds the core with legend64's vector unit (V 1.0, 128-bit registers; `RVV=0` leaves it out),
beside the second issue slot: bitstream 00003019, 75 MHz, timing met with 0.060 ns to spare, about 10,700
LUTs more than 00003018. It is the one in the board's flash, and the card's `legend64/` has a kernel with
`CONFIG_RISCV_ISA_V` and a device tree with `v` (`RVV=1 VIDEO=lowrisc-fb` to legend64's `linux/build-dtb.sh`),
so the board comes up from power-on with `v` in `/proc/cpuinfo` and the frame buffer console.

Under that Debian, against the same loops in C at `-O2` for RV64GC (legend64's `sw/vbench/vdemo.c`, 4096
elements, results compared): 32-bit add 2.4 to 2.7 times as fast, 32-bit `y += a x` 1.1 to 1.2, the same in
doubles 1.0 to 1.3, a 16 KiB copy the same. `linux/vplasma.c` is the graphics that gains most: a moving
plasma on `/dev/fb0`, each line `wave1[x + a] + wave2[x + b] + c` on bytes, 128 pixels a vector instruction at
LMUL 8, written straight into the frame buffer; it draws five seconds with the C loop and five with the vector
one in turn and writes each one's frame rate on the screen. Measured: 8.2 frames a second scalar, 49.5 vector
(six times), with the two pictures the same to the pixel.

## 1920 x 1080, and the graphics in the main memory (bitstreams 00003023 to 00003027)

The pixel clock is the display's own from 00003023: an MMCM makes 148.5 MHz from the board's 200 MHz
(`g_pix` in `chip_top.sv`; the two clocks are declared unrelated in `constraint/hdmi.xdc`), and the display
leaves reset set for CEA's 1920 x 1080 at 60 Hz (2200 x 1125 in all, both syncs high): 120 columns by 45 rows
of 16 x 24 cells. `fstore2.v` has two clocks for it, the register port's and the pixels'.

00003023 kept the graphics a byte a pixel in block memory (1920 x 1080: 512 of the device's 1030 blocks, 81 %
of them used in all). From 00003024 the frame buffer is 32 bits a pixel (`0x00RRGGBB`: Linux's XRGB8888) in
the last 8 MiB of the DDR3, which the device tree therefore keeps from Linux (`memory` is 0x3f80_0000 long);
block memory is back to 32 %.

* `ddr_share.sv` puts the display beside the cache's line adapter on LiteDRAM's native port. The cache goes
  first whenever both wait; two short queues remember whose each read's data and each write's data is (the
  controller keeps the order of the commands).
* `fb_ddr.sv` reads the picture ahead: a scan line is 120 lines of the memory, read with up to eight commands
  on their way into a buffer of four scan lines (eight block memories), from two scan lines before it is
  shown, the first of a frame in the flyback. The pixel side reads the buffer on its own clock.
* The processor's side is still the register port, at `0x4080_0000`: the frame buffer is not behind the cache
  (which writes back when it pleases, and the display reads the memory itself). Written bytes are gathered
  into four lines kept in `fb_ddr.sv`, each sent to the memory with its byte enables when its place is wanted,
  when it is read, or within half a millisecond; a read is from one more line kept there.
* Scrolling (00003025): the screen's first scan line is a register, taken at a frame's beginning, and the
  picture goes round at 1080, so a text screen is scrolled by one write and a row cleared. `lowrisc_fb.c`
  offers it as wrap-around panning (`ywrapstep`); the kernel's console uses it with
  `CONFIG_FRAMEBUFFER_CONSOLE_LEGACY_ACCELERATION` and a font whose height divides 1080 (`CONFIG_FONT_10x18`:
  192 x 60). Without it the console draws every character again for each new line.

The last memory line of the 8 MiB is not memory but the frame buffer's own registers (doublewords at
`0x40ff_ffc0`):

| | |
|---|---|
| 0 | scan lines that began before they were all fetched |
| 1 | scan lines fetched |
| 2 | lines of the memory written |
| 3 | the scan line being fetched and the scan lines begun this frame |
| 4 | written: bits 10:0 the memory's scan line shown at the top, 26:16 the number the picture goes round in (0 leaves it) |
| 5 | written: bits 3:0 reads on their way at once (8), bit 4 reads and writes kept apart in `ddr_share.sv`, 11:8 clocks between them |
| 6 | a sum over all the lines fetched for the last whole frame, and above it the number of frames whose sum was not the one before's |

Registers 5 and 6 were put in to find a fault and are left there. In 00003024 and 00003025 a picture that was
being drawn showed bursts of wrong pixels: after the command of a written line had gone, the picture's reads
went on while the write's data was waited for, but with the written line's address, so the display was given
what had just been drawn in place of its own sixteen pixels. No scan line was late (register 0 stood at
nought), and the simulation had drawn almost nothing while it compared a frame. Register 6 counted it on the
board (a still picture, six seconds of each load: 272 of 360 frames changed while the frame buffer was written,
none with reads and writes kept apart or under any other load), and `tb_video.sv` now draws all through a
compared frame (405 728 wrong pixels with the old line, none with the address taken from the command's kind).
Fixed in 00003027.

Tried on the board (00003027, 75 MHz: worst slack +0.327 ns, hold +0.049 ns; kernel 6.18 with the drivers
here, Debian from the card by `sdhci`; an iiyama ProLite X2483HSU on the HDMI connector):

* the monitor's text and its `v`, Linux's frame buffer console at 192 x 60 scrolling by the register;
* a still picture with the memory copied at 43 MB/s, the frame buffer read at 34 MB/s and written at 39 MB/s:
  no frame changed, no scan line late (`linux/fbload.c`, which makes one kind of load and reads the registers above);
* `showpic` and `slideshow` (52 pictures of 24 bits, started by systemd at boot).

A build aiming at 100 MHz (00003022) missed timing by 0.8 ns and restarted the kernel a second into its
boot. 100 MHz was met later, with a longer way through Vivado: see below.

`linux/fbtest.c` and `linux/vplasma.c` are still written for a byte a pixel and stop on this frame buffer.

    make hdmi-test       # build/hdmi_test/hdmi_test.bit: a test card; colour bars and whole colours on the push-buttons
    make sim-hdmi-test

In simulation (`make sim-video`, then `build/sim-video/video_tb +ppm=<file>`) text is written through the
register port and a frame is measured at the pins: 2200 x 1125 clocks, a picture of 1920 x 1080, the syncs' lengths
and place, the set-up's I2C messages; the frame is written out as a picture. Then the frame buffer is written
and every pixel of a frame of graphics compared at the pins (`+gppm=<file>` for that picture). `make sim` has
the display beside the SD host: the monitor's prompt must be on its screen at the end (`+screen` prints the
screen), and its `v` must find the frame buffer right and leave its picture there.

    make sim         # then, in the legend64 checkout: <this directory>/build/sim/sd_tb   (+nosd: an empty slot)
    make bitstream   # build/out/chip_top.bit, 75 MHz, dual issue, vector unit (RVV=0: without)

## 100 MHz

`make bitstream100` builds the same design (1 MiB cache, dual issue, vector unit, bit manipulation) for 100 MHz:
bitstream 0000E005, setup +0.010 ns and hold +0.031 ns, no endpoint of 86,061 failing. Nothing in the RTL was changed
for it. Nine tenths of the delay of the worst paths is wiring between the core and the cache, and what helped was
(`script/timing/close100.sh`, with the worst setup slack after each step):

| step | slack, ns |
|---|---|
| synthesis with `-retiming`; placed as if the period were 0.3 ns shorter, routed at 10 ns (`place.tcl`) | -0.252 |
| physical optimisation in turn with the router's clean-up, two lists of steps (`post.tcl`) | -0.122, -0.053 |
| the wiring taken out, routed again (`NoTimingRelaxation`) and optimised again (`reroute.tcl`) | -0.001 |
| one kind of move at a time, 0.030 ns tighter than needed (`finish.tcl`) | +0.010 |

Without `-retiming` the first step ends at -0.445 ns. Smaller caches, a core without the bit-manipulation unit or the
late ALU, and placing the core by hand around the cache all came out worse. The margin is thin and the result is one
layout's: the same design differs by 0.2 ns and more between placements, so after a change to the RTL the
steps may end short of 100 MHz. At 95 MHz the first two steps were enough, with 0.001 ns
to spare.

On the board (by JTAG, Debian over NFS): CoreMark 330 a second, 344 with Zba, Zbb, Zbs, Zbc and Zicond (280 and 291 at 85 MHz).

## The GPU (branch `lumiere-gpu`)

`LEGEND_GPU=compute` or `gfx` in `make bitstream`'s environment puts the Lumiere GPU (ATG1,
https://github.com/awemorris/lumiere-gpu, zlib licence) beside the core. Its sources are not here: `LEGEND_LUMIERE` is a
checkout of it (default `build/lumiere/src`), and the version used is `8fc44338a34a23af5c723222feb85fbed680aa04` of 20 December
2026. Its author does not clear it of patents and leaves the risk of making it in hardware with whoever does. Without
`LEGEND_GPU` nothing of it is built.

| | |
|---|---|
| `src/gpu_periph.sv` | the GPU as a device: registers, memory, one interrupt; no display and no memory of its own |
| `src/gpu_bridge.sv` | its register slave on the register port, and its memory master on the device port into the cache |
| `gpu/compute`, `gpu/gfx` | its settings (`atg_config.vh`): the project's two minimal forms for an FPGA, with the changes below |
| `gpu/gfxblt` | the graphics form with the fill and copy unit: the one the bitstreams on the board are built with |
| `gpu/slim.sh` | the GPU's source as these builds use it (`LEGEND_LUMIERE`): see "Clock rates with the GPU" |
| `tb/build_gpu.sh` | the simulations: the bridge on the real cache with random traffic, and the GPU itself behind it |

Its registers are 128 KiB at `0x4010_0000`, its interrupt is PLIC source 3, and its memory traffic goes through the cache after
the Ethernet MAC's and the SD host's, a 64-byte line at a time in doublewords. So the processor and the GPU see one memory, as
its Linux driver expects; the price is the port's speed. The frame buffer (`0x4080_0000`) it reaches as the processor does, by the
display's port, which the two share (`gpu_fb_arb`): the display does not see what is in the cache. Any other address, and the
display's registers at the end of the frame buffer, is answered with a decode error.

Found on the way: the GPU's own second-level cache must be off (`CFG_MC_L2_CACHE_KB` 0): with the 4 KiB of the project's
compute form, the fence in memory was never written. Its firmware takes some 470,000 clock cycles to start. The compute form has the
fill and copy unit (`CFG_HAS_BLT` 1) here, which the project's has not. In simulation that form starts its firmware, opens
a session with page tables, fills and copies a buffer through them, in memory and on the screen, and raises its interrupt. The
graphics form has done the same in memory, its firmware doing the fills and copies. No shader has been run. Its Linux
driver is for PCI only and would need a platform binding.

Since then the graphics form has run on the board: Linux's driver for it as a platform device (`linux/gpu`), OpenGL through
Mesa, an X driver (`linux/xorg`) and OpenGL scenes (`linux/demo`).

### Clock rates with the GPU
The GPU's source as built here is `gpu/slim.sh`'s output: Lumiere's RTL keeps many registers and LUTs as they are
(`dont_touch`, `keep`, `equivalent_register_removal`) for its own boards' timing, and those attributes are renamed to mean
nothing. But then Vivado merged the copies of the command processor's store pipe (`atg_cp_st_pipe.v`, one for each unit)
into one register wired across the chip: 12.7 ns of wiring and no logic, the GPU's worst paths at 75 MHz. `slim.sh`
keeps those copies apart; no clock cycle is added.

`gpu/gfxblt`, 1 MiB cache, dual issue, vector unit, the core on the memory controller's clock (`fpga/litedram/build<MHz>`):

| | clock | worst setup slack |
|---|---|---|
| `make bitstream`'s steps, store pipes merged (0000E379, on the board since 20 December) | 75 MHz | +0.216 ns |
| `make bitstream`'s steps, store pipes merged | 85 MHz | -0.064 ns |
| `script/timing/close.sh` (synthesis with retiming, then the 100 MHz steps), store pipes merged (0000E386) | 85 MHz | +0.118 ns |
| `close.sh`, store pipes merged | 90 MHz | -0.021 ns after the first steps after routing |
| `close.sh`, store pipes apart (0000E490) | 90 MHz | +0.002 ns |
| `close.sh`, either | 100 MHz | -1.15 ns |

0000E490 on the board: the GPU's tests and `xcheck`'s pictures right, CoreMark 298 a second, the OpenGL scenes a quarter faster
than at 75 MHz. At 100 MHz nineteen in twenty of the worst paths are the core's and the cache's, the ones met at 100 MHz
without the GPU: with it, 263,000 LUTs (87 %) against 55,000, and the core's logic is no longer placed close together.

    LEGEND_GPU=gfxblt LEGEND_LUMIERE=<slim.sh's output> LEGEND_ETH=... LEGEND_LITEDRAM=$PWD/../litedram/build90 \
      LEGEND_BOOT_HEX=<make monitor's boot.hex for that controller> script/timing/close.sh ../.. build/out90 0000E490 90

`close.sh` is `close100.sh` for any clock; these builds ran its steps from a script of their own, not from it.
