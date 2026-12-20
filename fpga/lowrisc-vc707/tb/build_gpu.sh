#!/bin/bash
# See LICENSE for license details.
# The GPU's simulations: tb/build_gpu.sh bridge|gpu <output directory> [compute|gfx]
#   bridge  gpu_bridge.sv on the real cache with random traffic from all sides (no GPU sources needed)
#   gpu     the GPU itself, from LEGEND_LUMIERE (its checkout), behind the bridge (some minutes; compute form)
# (VERILATOR: 5.054 is known to work; the simulator Debian's 5.032 makes of these crashes as it starts)
set -e -o pipefail
here=$(cd "$(dirname "$0")" && pwd); cd "$here/.."; L=$(cd ../.. && pwd)
what=$1; out=$(mkdir -p "$2" && cd "$2" && pwd); form=${3:-compute}
T=${LEGEND64_TOOLS:-$(cd "$(git -C "$L" rev-parse --path-format=absolute --git-common-dir)/.." && pwd)}
V=${VERILATOR:-verilator}; [ -z "$VERILATOR" ] && [ -x "$T/tools/verilator/bin/verilator" ] && V=$T/tools/verilator/bin/verilator
O="--binary --timing -O3 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-INITIALDLY -Wno-MULTIDRIVEN -j 8 --top-module tb -Mdir $out/obj"
R="src/gpu_bridge.sv ../rtl/legend_cache.sv ../rtl/legend_ram.sv"
case $what in
  bridge) $V $O -o ../gpu_bridge_tb --assert --x-assign unique tb/tb_gpu_bridge.sv $R > "$out/verilator.log" 2>&1 || { grep -A6 '%Error' "$out/verilator.log"; exit 1; }
          for s in $(seq ${SEEDS:-10}); do "$out/gpu_bridge_tb" +verilator+seed+$s +verilator+rand+reset+2 | grep -E 'ERROR|PASS|FAIL'; done ;;
  gpu)    S=${LEGEND_LUMIERE:-$here/../build/lumiere/src}
          $V $O -o ../gpu_tb --output-split 8000 "-GFW=\"$S/fw/cp/images/atg1-cp-kc705\"" "+incdir+gpu/$form" "+incdir+$S/include" tb/tb_gpu_periph.sv src/gpu_periph.sv $R \
            $(find "$S/rtl" -name '*.v' | grep -v /bsp/) > "$out/verilator.log" 2>&1 || { grep -A6 '%Error' "$out/verilator.log"; exit 1; }
          "$out/gpu_tb" ;;
  *) sed -n 3,6p "$0"; exit 2 ;;
esac
