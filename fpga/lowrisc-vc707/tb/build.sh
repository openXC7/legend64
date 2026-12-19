#!/bin/bash
# See LICENSE for license details.
# Build the simulator of the VC707's SD slot (tb_sd.sv) and the monitor it runs:
#   [LEGEND64=<legend64 checkout, default the one this is in>] tb/build.sh <output directory> [more Verilator options, e.g. -GDUAL_ISSUE=1]
# then, from the legend64 checkout (the monitor's image is read from there):  <output directory>/sd_tb [+nosd] [+sdlog]
set -e
here=$(cd "$(dirname "$0")" && pwd)
L=${LEGEND64:-$(cd "$here/../../.." && pwd)}; out=$(mkdir -p "$1" && cd "$1" && pwd); shift
T=${LEGEND64_TOOLS:-$(cd "$(git -C "$L" rev-parse --path-format=absolute --git-common-dir)/.." && pwd)}       # (a worktree has no tools/)
rm -f "$out/boot_sdsim.hex"      # (its dependencies do not know this board's driver)
make -s -C "$L/fpga/sw" OUT="$out" ROOT="$T" SD_DEFS="-DLOWRISC_SD -DLOWRISC_HID -I$here/../sw" "$out/boot_sdsim.hex" > "$out/monitor.log" 2>&1 || { tail "$out/monitor.log"; exit 1; }
V=${VERILATOR:-verilator}; [ -z "$VERILATOR" ] && [ -x "$T/tools/verilator/bin/verilator" ] && V=$T/tools/verilator/bin/verilator
W="-Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-CASEINCOMPLETE -Wno-UNUSED -Wno-UNOPTFLAT -Wno-PINMISSING -Wno-DECLFILENAME -Wno-BLKSEQ -Wno-TIMESCALEMOD -Wno-GENUNNAMED -Wno-INITIALDLY -Wno-VARHIDDEN -Wno-IMPORTSTAR -Wno-UNSIGNED -Wno-CMPCONST -Wno-MULTIDRIVEN -Wno-BLKANDNBLK -Wno-STMTDLY -Wno-INFINITELOOP -Wno-SELRANGE -Wno-IMPLICIT"
cd "$L"
BM=; [ -f rtl/legend64_bm.sv ] && BM=rtl/legend64_bm.sv      # (a checkout with the bit-manipulation unit)
$V --binary --timing -O3 --x-assign 0 --x-initial 0 -j 4 $W --top-module tb -Mdir "$out/obj" -o ../sd_tb "$@" "+define+BOOT_HEX=\"$out/boot_sdsim.hex\"" "+incdir+$here/../src" \
  "$here/tb_sd.sv" fpga/tb/sd_model.sv "$here/../src/sd_periph.sv" "$here/../src/sdhci_regs.sv" "$here/../src/video_periph.sv" "$here/../src/fstore2.v" "$here/../src/fb_ddr.sv" "$here/ddr_native_model.sv" "$here/../src/hdmi_adv7511.sv" \
  "$here/../src/sd_top.sv" "$here/../src/sd_cmd_serial_host.v" "$here/../src/sd_data_serial_host.sv" "$here/../src/sd_crc_7.v" "$here/../src/sd_crc_16.v" \
  fpga/rtl/legend64_soc.sv fpga/rtl/legend_cache.sv fpga/rtl/legend_ram.sv fpga/rtl/legend_uart16550.sv fpga/rtl/legend_plic.sv \
  fpga/rtl/legend_eth.sv fpga/rtl/legend_mdio.sv fpga/rtl/legend_flash.sv rtl/legend64.sv rtl/legend64_rvc.sv rtl/legend64_fpu.sv rtl/legend64_vec.sv $BM > "$out/verilator.log" 2>&1 || { grep -A6 "%Error" "$out/verilator.log" | head -40; exit 1; }
echo "built $out/sd_tb"
