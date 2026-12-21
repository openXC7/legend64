#!/bin/bash
# See LICENSE for license details.
# The GPU's source as the VC707 builds use it: slim.sh <Lumiere checkout> <output directory>
# Lumiere's RTL keeps many registers and LUTs as they are (dont_touch, keep, equivalent_register_removal) for its
# own boards' timing; here those attributes are renamed so that they mean nothing, and Vivado may optimise across
# them. Except the copies of the command processor's store pipe (atg_cp_st_pipe.v): those stay one for each unit,
# each next to the unit it feeds (otherwise they are merged into one register with a fan-out across the chip).
# PIPES=merged: without that, as for bitstream 0000E379 (release 0.3.0-gpu).
set -eu
src=$1; out=$2; mkdir -p "$out/fw/cp"
cp -r "$src/rtl" "$src/include" "$out/"; cp -r "$src/fw/cp/images" "$out/fw/cp/"; cp "$src"/LICENSE* "$out/" 2>/dev/null || true
find "$out/rtl" -name '*.v' | xargs sed -i -E 's/\bdont_touch( *= *"(true|yes)")/atg_dt\1/gI; s/\bkeep( *= *"(true|yes)")/atg_kp\1/gI; s/\bequivalent_register_removal( *= *"no")/atg_er\1/gI'
[ "${PIPES:-}" = merged ] || sed -i -E 's/\(\* atg_kp = "true", atg_er = "no" \*\)/(* equivalent_register_removal = "no", max_fanout = 64 *)/; s/\(\* atg_kp = "true", clock_buffer_type = "none", max_fanout = 32, atg_er = "no" \*\)/(* equivalent_register_removal = "no", clock_buffer_type = "none", max_fanout = 32 *)/' "$out/rtl/gpu/top/atg_cp_st_pipe.v"
