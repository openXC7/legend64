#!/bin/bash
# See LICENSE for license details.
# Simulate the HDMI test card:  hdmi_test/sim.sh <output directory> [+bars]
# A frame's timing is measured at the pins and the frame compared with the card, pixel by pixel.
set -e
here=$(cd "$(dirname "$0")" && pwd)
out=$(mkdir -p "$1" && cd "$1" && pwd); shift
L=$(cd "$(dirname "$0")/../../.." && pwd); T=${LEGEND64_TOOLS:-$(cd "$(git -C "$L" rev-parse --path-format=absolute --git-common-dir)/.." && pwd)}
V=${VERILATOR:-verilator}; [ -z "$VERILATOR" ] && [ -x "$T/tools/verilator/bin/verilator" ] && V=$T/tools/verilator/bin/verilator
python3 "$here/mkcard.py" "$out"
W="-Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-CASEINCOMPLETE -Wno-UNUSED -Wno-DECLFILENAME -Wno-BLKSEQ -Wno-TIMESCALEMOD -Wno-INITIALDLY -Wno-MULTITOP -Wno-PINMISSING -Wno-STMTDLY"
$V --binary --timing -O3 --x-assign 0 --x-initial 0 -j 4 $W --top-module tb -Mdir "$out/obj" -o ../hdmi_test_tb \
  "-GCARD_MEM=\"$out/card.mem\"" "-GPAL_MEM=\"$out/palette.mem\"" "-GDET_MEM=\"$out/detail.mem\"" \
  "$here/tb_hdmi_test.sv" "$here/hdmi_test_top.sv" "$here/../src/hdmi_adv7511.sv" > "$out/verilator.log" 2>&1 || { grep -A6 "%Error" "$out/verilator.log" | head -40; exit 1; }
"$out/hdmi_test_tb" +ppm="$out/frame.ppm" "$@" | grep "@@"
case " $* " in *" +bars "*) python3 "$here/check_frame.py" "$out/frame.ppm" "$out" bars;; *) python3 "$here/check_frame.py" "$out/frame.ppm" "$out";; esac
