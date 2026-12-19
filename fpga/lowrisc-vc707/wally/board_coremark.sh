#!/bin/bash
# CoreMark on the VC707 with Wally in legend64's system: a bare program through the monitor's network loader,
# then Linux with an initramfs that has the benchmarks (/bench/run.sh), both read on the UART.
# Must run under the board lock:
#   ~/synthgui-work/mapper-bisect/board-run.sh rv64g "<purpose>" -- wally/board_coremark.sh <bitstream> <dir>
# <dir> has coremark.bin (bare, linked at 0x8000_0000), fw_jump.bin, Image, bench.dtb, initramfs.cpio.gz.
# JTAG load only; the BPI flash is never written. The board must not be running a Linux of ours (halt it first).
set -u
[ -n "${BOARD_LOCK_HELD:-}" ] || { echo "run this through board-run.sh" >&2; exit 2; }
bit=${1:?bitstream}; d=${2:?directory}
sc=${LEGEND64:-$(cd "$(dirname "$0")/../../.." && pwd)}/fpga/scripts
# the board may answer only as the monitor (its loader answers); a Linux there must be halted first, not here
if ping -c 2 -W 1 192.168.1.51 > /dev/null && ! timeout 15 python3 $sc/netload.py 2>/dev/null | grep -q "monitor at"; then
  echo "192.168.1.51 answers and is not the monitor: halt what runs there first" >&2; exit 3
fi
# The monitor is legend64's, whose one cache serves fetches and stores alike: it starts what it has loaded with no
# fence.i. Wally fetches through its own instruction cache from memory that the last 16 KiB written (still in its
# data cache) have not reached. A megabyte written elsewhere after the files pushes them out. (The right cure is
# fence.i in the monitor's boot(); that is a new bitstream.)
pad=$d/pad.bin; [ -f $pad ] || head -c 1048576 /dev/zero > $pad
load() {
  # a key in the monitor's three seconds before it starts what is on the card, then its prompt
  (python3 $sc/serial.py chat ${1:-240} "any key for the prompt" " " "> " "" 2>&1) & cap=$!
  sleep 0.5
  $HOME/synthgui/build-deps/prefix/bin/openFPGALoader --cable digilent --freq 15000000 "$bit" 2>&1 | tr "\r" "\n" | grep -E "isc_done" | tail -1
  wait $cap; echo
}
if [ -z "${SKIP_BARE:-}" ]; then
  echo "=== bare CoreMark"
  load
  ping -c 2 -W 1 192.168.1.51 > /dev/null
  (sleep 1; python3 $sc/netload.py $d/coremark.bin@80000000 $pad@8f000000 --jump 80000000 1>&2) &
  python3 $sc/serial.py capture 60 --until "BP Class Wrong"
  wait; echo
fi
[ -n "${SKIP_LINUX:-}" ] && exit 0
echo "=== Linux"
load
ping -c 2 -W 1 192.168.1.51 > /dev/null
(sleep 1; python3 $sc/netload.py $d/fw_jump.bin@80000000 $d/Image@80200000 $d/bench.dtb@86000000 $d/initramfs.cpio.gz@88000000 $pad@8f000000 \
    --jump 80000000 --arg 86000000 1>&2) &
python3 $sc/serial.py chat ${LINUX_WAIT:-400} "~ # " "/bench/run.sh^" "bench done" ""
wait
