#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# One release's files again, from its tag: scripts/release.sh <0.1.0|0.2.0|0.3.0-gpu|gpu90> <output directory>
# (the top-level Makefile's release-* and gpu90 targets). Each tag is checked out in <output>/src with the submodules
# its build reads; the toolchain is $LEGEND64_TOOLS's. gpu90 is built from this checkout, not a tag.
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd); v=$1; mkdir -p "$2"; out=$(cd "$2" && pwd)
T=${LEGEND64_TOOLS:-$here}; V=${VIVADO:-/opt/Xilinx/Vivado/2020.2/bin/vivado}; V1=${VIVADO_2020_1:-/opt/Xilinx/Vivado/2020.1/bin/vivado}
LUM_URL=https://github.com/awemorris/lumiere-gpu; LUM_REV=8fc44338a34a23af5c723222feb85fbed680aa04
lumiere() { # the GPU's source as the builds use it, in $out/gpu: <PIPES (merged or "")>
    local s=${LUMIERE:-$out/lumiere}
    [ -n "${LUMIERE:-}" ] || [ -d "$s/.git" ] || git clone -q "$LUM_URL" "$s"
    [ ! -d "$s/.git" ] || [ "$(git -C "$s" rev-parse HEAD)" = $LUM_REV ] || git -C "$s" checkout -q --detach $LUM_REV
    rm -rf "$out/gpu"; PIPES=$1 "$here/fpga/lowrisc-vc707/gpu/slim.sh" "$s" "$out/gpu"; }
checkout() { # <tag>: its source in $out/src, with its submodules, and the toolchain linked in
    local w=$out/src
    [ -d "$w" ] || git -C "$here" worktree add -q --detach "$w" "$1"
    [ "$(git -C "$w" rev-parse HEAD)" = "$(git -C "$here" rev-parse "$1^{commit}")" ] || { echo "$w is not $1: remove it (git worktree remove)" >&2; exit 1; }
    git -C "$w" submodule update -q --init third_party/litex third_party/synthgui
    mkdir -p "$w/tools"; [ -e "$w/tools/root" ] || ln -s "$T/tools/root" "$w/tools/root"; echo "$w"; }
sums() { (cd "$out" && sha256sum "$@" > SHA256SUMS && cat SHA256SUMS); }
case $v in
0.1.0)  # 100 MHz, no SD or display; Vivado 2020.1
    w=$(checkout v0.1.0); make -C "$w/fpga/sw" OUT="$out/mon" "$out/mon/boot.hex"
    sed "s#\$root/build/fpga/boot.hex#$out/mon/boot.hex#" "$w/fpga/scripts/build.tcl" > "$out/build.tcl"
    (cd "$out" && "$V1" -mode batch -nojournal -log vivado.log -source build.tcl -tclargs "$w" "$out/out" 10.0 100000000 0000200e litedram 14 8 8 12 > vivado.out 2>&1)
    cp "$out/out/legend64_vc707.bit" "$out/"; python3 "$w/fpga/scripts/bit2flash.py" "$out/legend64_vc707.bit" "$out/flash.img"
    sums legend64_vc707.bit flash.img;;
0.2.0)  # 100 MHz, SD and display; make bitstream100 (some five hours)
    w=$(checkout v0.2.0)
    make -C "$w/fpga/lowrisc-vc707" bitstream100 OUT="$out/b" LEGEND64="$w" LEGEND64_TOOLS="$w" VIVADO="$V" ETH="$w/third_party/synthgui/projects/vc707_ethmin-src"
    cp "$out/b/out100/chip_top.bit" "$out/legend64_vc707_100mhz.bit"; python3 "$w/fpga/scripts/bit2flash.py" "$out/legend64_vc707_100mhz.bit" "$out/flash_100mhz.img"
    sums legend64_vc707_100mhz.bit flash_100mhz.img;;
0.3.0-gpu)  # 75 MHz with the GPU, its store pipes merged as they were (some one and a half hours)
    w=$(checkout v0.3.0-gpu); lumiere merged
    LEGEND_GPU="$here/fpga/lowrisc-vc707/gpu/gfxblt" LEGEND_LUMIERE="$out/gpu" make -C "$w/fpga/lowrisc-vc707" bitstream OUT="$out/b" BUILD_ID=0000E379 \
        LEGEND64="$w" LEGEND64_TOOLS="$w" VIVADO="$V" LITEDRAM="$w/fpga/litedram/build75" ETH="$w/third_party/synthgui/projects/vc707_ethmin-src"
    cp "$out/b/out/chip_top.bit" "$out/legend64_vc707_gpu_75mhz.bit"; sums legend64_vc707_gpu_75mhz.bit;;
gpu90)  # 90 MHz with the GPU, from this checkout: script/timing/close.sh (some three hours)
    git -C "$here" submodule update -q --init third_party/litex third_party/synthgui; lumiere ""
    B=$here/fpga/lowrisc-vc707; make -C "$B" monitor OUT="$out/mon" LITEDRAM="$here/fpga/litedram/build90" LEGEND64_TOOLS="$T"
    LEGEND_GPU=$B/gpu/gfxblt LEGEND_LUMIERE=$out/gpu LEGEND_ETH=$here/third_party/synthgui/projects/vc707_ethmin-src LEGEND_LITEDRAM=$here/fpga/litedram/build90 \
        LEGEND_BOOT_HEX=$out/mon/boot.hex VIVADO=$V "$B/script/timing/close.sh" "$here" "$out/b" 0000E490 90
    cp "$out/b/chip_top.bit" "$out/legend64_vc707_gpu_90mhz.bit"; sums legend64_vc707_gpu_90mhz.bit;;
*) echo "usage: $0 <0.1.0|0.2.0|0.3.0-gpu|gpu90> <output directory>" >&2; exit 2;;
esac
