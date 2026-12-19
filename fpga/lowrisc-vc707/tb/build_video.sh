#!/bin/bash
# See LICENSE for license details.
# Build the simulator of the text display on its own (tb_video.sv):  tb/build_video.sh <output directory>
# then  <output directory>/video_tb [+ppm=<file>: the frame as a picture] [+noi2c: do not wait for the I2C set-up]
set -e
here=$(cd "$(dirname "$0")" && pwd)
out=$(mkdir -p "$1" && cd "$1" && pwd); shift
L=$(cd "$(dirname "$0")/../../.." && pwd); T=${LEGEND64_TOOLS:-$(cd "$(git -C "$L" rev-parse --path-format=absolute --git-common-dir)/.." && pwd)}
V=${VERILATOR:-verilator}; [ -z "$VERILATOR" ] && [ -x "$T/tools/verilator/bin/verilator" ] && V=$T/tools/verilator/bin/verilator
W="-Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-CASEINCOMPLETE -Wno-UNUSED -Wno-DECLFILENAME -Wno-BLKSEQ -Wno-TIMESCALEMOD -Wno-INITIALDLY -Wno-MULTITOP"
$V --binary --timing -O3 --x-assign 0 --x-initial 0 -j 4 $W --top-module tb -Mdir "$out/obj" -o ../video_tb "$@" "+incdir+$here/../src" \
  "$here/tb_video.sv" "$here/ddr_native_model.sv" "$here/../src/video_periph.sv" "$here/../src/fstore2.v" "$here/../src/fb_ddr.sv" "$here/../src/ddr_share.sv" "$here/../src/hdmi_adv7511.sv" > "$out/verilator.log" 2>&1 || { grep -A6 "%Error" "$out/verilator.log" | head -40; exit 1; }
echo "built $out/video_tb"
