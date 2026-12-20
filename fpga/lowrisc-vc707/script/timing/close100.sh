#!/bin/bash
# See LICENSE for license details.
# The 100 MHz bitstream, in the steps that met timing (README.md, "100 MHz"). Each step is a Vivado of its own
# in a directory of its own under <out>; a step that is done is not run again. Stops at the first that meets timing.
# usage: close100.sh <legend64 checkout> <out> <build id, 8 hex digits>
# environment (make bitstream100 sets it): LEGEND_ETH, LEGEND_LITEDRAM, LEGEND_BOOT_HEX, VIVADO
set -eu
root=$1; mkdir -p "$2"; out=$(cd "$2" && pwd); id=$3
here=$(cd "$(dirname "$0")" && pwd); V=${VIVADO:-/opt/Xilinx/Vivado/2020.2/bin/vivado}
step() { # <name> <script> <arguments>
    n=$1; s=$2; shift 2; mkdir -p "$out/$n"; cd "$out/$n"
    if [ ! -f done ]; then "$V" -mode batch -nojournal -log vivado.log -source "$s" -tclargs "$@" > vivado.out 2>&1 && touch done; fi
    echo "$n: $(grep -a '^STAGE' vivado.out | tail -1)"
    if [ -f chip_top.bit ]; then cp chip_top.bit timing.rpt "$out/"; echo "timing met: $out/chip_top.bit"; exit 0; fi
}
export LEGEND_DUAL=1 LEGEND_RVV=1 LEGEND_CORE=legend64 LEGEND_SYNTH=-retiming LEGEND_SYNTH_ONLY=1
step synth "$here/../build.tcl" "$root" "$out/synth" 10.000 100000000 "$id" litedram 14 8 6 12 1
step place "$here/place.tcl" "$out/synth/synth.dcp" ExtraTimingOpt AggressiveExplore 0.300 4
step post1 "$here/post.tcl" "$out/place/route.dcp" 1
step post2 "$here/post.tcl" "$out/post1/route.dcp" 2
step reroute "$here/reroute.tcl" "$out/post2/route.dcp" NoTimingRelaxation 0 0
step finish "$here/finish.tcl" "$out/reroute/route.dcp"
echo "timing NOT met: $out/finish/timing.rpt"; exit 1
