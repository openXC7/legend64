#!/bin/bash
# See LICENSE for license details.
# close100.sh's steps at another clock, and with the GPU if LEGEND_GPU is set (build.tcl): synthesis with retiming,
# placement with a margin, optimisation after routing, routing again, finishing moves; stops when timing is met.
# usage: close.sh <legend64 checkout> <out> <build id, 8 hex digits> <MHz>
# environment: LEGEND_ETH, LEGEND_LITEDRAM (generated for that clock: fpga/litedram/build<MHz>), LEGEND_BOOT_HEX (the
# monitor built against it), VIVADO; for the GPU, LEGEND_GPU and LEGEND_LUMIERE (gpu/slim.sh's output)
set -eu
root=$1; mkdir -p "$2"; out=$(cd "$2" && pwd); id=$3; mhz=$4
here=$(cd "$(dirname "$0")" && pwd); V=${VIVADO:-/opt/Xilinx/Vivado/2020.2/bin/vivado}
period=$(awk -v m=$mhz 'BEGIN{printf "%.3f", 1000/m}'); hz=$((mhz * 1000000))
step() { # <name> <script> <arguments>
    n=$1; s=$2; shift 2; mkdir -p "$out/$n"; cd "$out/$n"
    if [ ! -f done ]; then "$V" -mode batch -nojournal -log vivado.log -source "$s" -tclargs "$@" > vivado.out 2>&1 && touch done; fi
    echo "$n: $(grep -a '^STAGE' vivado.out | tail -1)"
    if [ -f chip_top.bit ]; then cp chip_top.bit timing.rpt "$out/"; echo "timing met: $out/chip_top.bit"; exit 0; fi
    [ -f done ] || { echo "$n failed: $out/$n/vivado.out"; exit 1; }
}
export LEGEND_DUAL=1 LEGEND_RVV=1 LEGEND_CORE=legend64
LEGEND_SYNTH=-retiming LEGEND_SYNTH_ONLY=1 step synth "$here/../build.tcl" "$root" "$out/synth" $period $hz "$id" litedram 14 8 6 12 1
step place "$here/place.tcl" "$out/synth/synth.dcp" ExtraTimingOpt AggressiveExplore 0.300 4
step post1 "$here/post.tcl" "$out/place/route.dcp" 1
step post2 "$here/post.tcl" "$out/post1/route.dcp" 2
step reroute "$here/reroute.tcl" "$out/post2/route.dcp" NoTimingRelaxation 0 0
step finish "$here/finish.tcl" "$out/reroute/route.dcp"
echo "timing NOT met: $out/finish/timing.rpt"; exit 1
