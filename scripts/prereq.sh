#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# What the top-level Makefile's targets need, found or not: scripts/prereq.sh (the Makefile passes its variables)
# Exits non-zero if something the bitstreams need is missing; the rest is reported for the targets that use it.
T=${LEGEND64_TOOLS:-$(cd "$(dirname "$0")/.." && pwd)}; ROOT=${ROOT:-/srv/nfs/fable64}
V=${VIVADO:-/opt/Xilinx/Vivado/2020.2/bin/vivado}; V1=${VIVADO_2020_1:-/opt/Xilinx/Vivado/2020.1/bin/vivado}
bad=0
have() { # <needed: 1 for the bitstreams> <what> <for> <test...>
    local need=$1 what=$2 why=$3; shift 3
    if "$@" > /dev/null 2>&1; then printf '  ok       %-46s %s\n' "$what" "$why"
    else printf '  MISSING  %-46s %s\n' "$what" "$why"; [ "$need" = 1 ] && bad=1; fi; }
echo "bitstreams (release-*, gpu90):"
have 1 "Vivado 2020.2 ($V)" "release-0.2.0, release-0.3.0-gpu, gpu90" test -x "$V"
have 0 "Vivado 2020.1 ($V1)" "release-0.1.0" test -x "$V1"
have 1 "riscv64-unknown-elf-gcc in \$LEGEND64_TOOLS/tools/root" "the boot monitor" test -x "$T/tools/root/usr/bin/riscv64-unknown-elf-gcc"
have 1 git "release sources (tags, submodules, Lumiere)" command -v git
have 1 python3 "flash images, LiteX" command -v python3
have 1 curl "Lumiere's and Mesa's sources" command -v curl
echo "software (kernel, kernel-gpu, dtb, opensbi, mesa, xorg, demo):"
have 0 "riscv64-linux-gnu-gcc in \$LEGEND64_TOOLS/linux/tools/root" "kernel, kernel-gpu, dtb, opensbi" test -x "$T/linux/tools/root/usr/bin/riscv64-linux-gnu-gcc"
have 0 "riscv64-linux-gnu-gcc, -g++ on the path" "mesa, xorg, demo" command -v riscv64-linux-gnu-g++
have 0 "meson, ninja, pkg-config" "mesa" bash -c 'command -v meson && command -v ninja && command -v pkg-config'
have 0 "python3 mako and yaml" "mesa" python3 -c 'import mako, yaml'
have 0 "the board's root \$ROOT ($ROOT)" "mesa, xorg, demo (sysroot)" test -f "$ROOT/usr/include/stdio.h"
have 0 "libdrm, X11 and EGL headers in \$ROOT" "mesa, xorg, demo" bash -c "test -f '$ROOT/usr/include/xf86drm.h' && test -f '$ROOT/usr/include/X11/Xlib.h' && test -f '$ROOT/usr/include/EGL/egl.h'"
have 0 "the X server's headers in \$ROOT (xserver-xorg-dev)" "xorg" test -f "$ROOT/usr/include/xorg/exa.h"
[ $bad = 0 ] || echo "something the bitstreams need is missing: see README.md, \"Building the releases\""
exit $bad
