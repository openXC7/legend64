#!/bin/sh
# six OpenGL programs at once, each in a window of its own: glwindows.sh [seconds; for ever without]
here=$(dirname "$0"); i=0; pids=
for s in 1 2 3 4 5 6; do
	[ -n "$1" ] && t="-t $1" || t="-f"
	"$here/gldemo" -w 240 -h 180 -x $((120 + i % 3 * 580)) -y $((90 + i / 3 * 480)) $t $s & pids="$pids $!"; i=$((i + 1))
done
trap 'kill $pids' INT TERM
wait
