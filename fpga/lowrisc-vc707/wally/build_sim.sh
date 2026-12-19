#!/bin/bash
# The simulator of legend64's system (fpga/tb/tb_linux.sv there) with Wally as the core.
#   build_sim.sh <output name>      -> $LEGEND64/build/sim/<name>
# LEGEND64: the legend64 checkout; CVW: the cvw checkout; LEGEND64_TOOLS: where tools/verilator is.
set -e
here=$(cd "$(dirname "$0")" && pwd)
L=${LEGEND64:-$(cd "$(dirname "$0")/../../.." && pwd)}; T=${LEGEND64_TOOLS:-$(cd "$(git -C "$L" rev-parse --path-format=absolute --git-common-dir)/.." && pwd)}; C=${CVW:-$HOME/cvw}
$here/mkconfig.sh $C $here/config > /dev/null
V=verilator; [ -x $T/tools/verilator/bin/verilator ] && V=$T/tools/verilator/bin/verilator
W="-Wno-fatal -Wno-WIDTH -Wno-CASEINCOMPLETE -Wno-UNUSED -Wno-UNOPTFLAT -Wno-PINMISSING -Wno-DECLFILENAME -Wno-BLKSEQ -Wno-TIMESCALEMOD -Wno-GENUNNAMED -Wno-INITIALDLY -Wno-VARHIDDEN -Wno-IMPORTSTAR -Wno-UNSIGNED -Wno-CMPCONST -Wno-MULTIDRIVEN -Wno-BLKANDNBLK -Wno-STMTDLY -Wno-INFINITELOOP -Wno-SELRANGE"
src=$(find $C/src -name '*.sv' ! -name 'cvw.sv' ! -name 'adrdecs.sv' ! -path '*/uncore/*' ! -path '*/rvvi/*' ! -path '*/wally/wallypipelinedsoc.sv' | sort)
cd $L; mkdir -p build/sim
$V --binary --timing -O3 --x-assign 0 --x-initial 0 $W ${VERILATOR_ARGS:-} --top-module tb -j 16 \
  -I$here/config -I$C/config/shared -Mdir build/sim/$1_obj -o ../$1 \
  $C/src/cvw.sv fpga/tb/tb_linux.sv fpga/tb/mdio_phy_model.sv \
  fpga/rtl/legend64_soc.sv fpga/rtl/legend_cache.sv fpga/rtl/legend_ram.sv fpga/rtl/legend_uart16550.sv fpga/rtl/legend_plic.sv \
  fpga/rtl/legend_eth.sv fpga/rtl/legend_mdio.sv fpga/rtl/legend_flash.sv fpga/rtl/litedram_line_adapter.sv \
  $here/legend64_wally.sv $here/config/adrdecs.sv $src $here/getenvval.cpp > build/sim/$1.log 2>&1 || { grep -v "Command Failed" build/sim/$1.log | grep -B3 -A6 -E "rror" | cut -c1-300 | tail -40; exit 1; }
echo built $L/build/sim/$1
