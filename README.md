# legend64 on the VC707, with lowRISC's SD host

The lowRISC system for the Xilinx VC707 with the legend64 core in the place of Rocket. What the board
needs is taken from legend64's own VC707 system (its repository, branch `dual-issue`): the core and its
cache, 1 GiB of DDR3 through a LiteDRAM controller (the Xilinx memory interface did not calibrate with
it), SGMII Ethernet, the 16550 UART, the configuration flash, the boot monitor, OpenSBI and mainline
Linux. From this repository comes the SD card: `sd_top` (`src/main/verilog`), in `src/sd_periph.sv`,
which is the SD section of `periph_soc.sv` on legend64's register port.

| | |
|---|---|
| `src/chip_top.sv` | the top level (from legend64's `fpga/rtl/legend64_vc707.sv`) |
| `src/sd_periph.sv` | registers, the 4 KiB buffer and the SD clock round `sd_top` |
| `src/sd_data_serial_host.sv` | `src/main/verilog`'s, with two changes made for this board (below) |
| `constraint/sd.xdc` | the SD clock; the pins are in legend64's `fpga/legend64_vc707.xdc` |
| `script/build.tcl`, `Makefile` | Vivado 2020.2: `make bitstream` |
| `sw/lowrisc_sd.h` | the boot monitor's driver: its `c` reports the slot and reads the card |
| `tb/` | simulation with a card model: `make sim` |
| `linux/lowrisc_sd.c` | lowRISC's Linux driver brought to mainline 6.18 for this system |

Memory map: the SD host's registers are doublewords at `0x4000_8000` (the register numbers of
lowRISC's drivers), its buffer is at `0x4000_c000`, its interrupt is PLIC source 4. Everything else is
legend64's map.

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
`tb/mkfatimg.py` makes a card image for the simulation (`sd_tb +sdboot +sdimg=<image>`).

What differs from `periph_soc.sv`:

* The SD clock is the system clock divided (as `sd_clock_divider`; once on it is never stopped), and it is not a clock inside the FPGA: the host runs on the system clock with enables at the SD clock's edges, so no divided clock is routed across the fabric to a clock buffer (`src/` has copies of `sd_top`, both engines and the CRCs changed for this), not a clock
  generator reprogrammed by the driver. Register 1 is the divider: SD clock = clk / (2 (n + 1)).
* The card's lines come in through two flip-flops on the system clock. With the level shifter's delay
  this limits the card's clock to about an eighth of the system clock.
* The data lines are driven high while command 0 is sent. The slot is behind an auto-direction level
  shifter (TXB0108) that keeps whatever level its lines last had; a card that sees DAT3 low at command 0
  goes to SPI mode and answers nothing afterwards.
* The slot's detect switch has no common connection on this board (SDIO_SDDET never moves): a card is
  taken to be present.

`sd_data_serial_host.sv` here has two changes to the one in `src/main/verilog`, both made for this
board in an earlier design: a transfer goes on from one block to the next (block count), and the card's
acknowledgement of a written block is only looked for once the host's own last bits have come back
through the pads (they arrive late, and a CRC ending in zeros looked like the acknowledgement).

    make sim         # then, in the legend64 checkout: <this directory>/build/sim/sd_tb   (+nosd: an empty slot)
    make bitstream   # build/out/chip_top.bit, 75 MHz, dual issue
