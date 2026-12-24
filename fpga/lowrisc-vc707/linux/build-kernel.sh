#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# The kernel for legend64 with lowRISC's SD host and display on the VC707: mainline linux-6.18.64 with
#   lowrisc_sd.c, sdhci-lowrisc.c   the SD slot ("lowrisc-mmc"; "lowrisc,sdhci" through the standard's registers)
#   lowrisc_con.c, lowrisc_fb.c     the display's text console ("lowrisc-vga") and its frame buffer ("lowrisc-fb")
#   legend_eth.c                    legend64's Ethernet (legend64's linux/drivers), with its PHY through MDIO
# put into the tree by lowrisc-vc707-kernel.patch (their Kconfig and Makefile lines), and the config
# lowrisc-vc707_defconfig (all of them built in, the vector extension, USB/IP's host and USB HID).
#
#   linux/build-kernel.sh            -> $OUT/Image, $OUT/kernel.config   (OUT default: build/linux here)
#   linux/build-kernel.sh menuconfig    edit the config, then save it back as lowrisc-vc707_defconfig
#   GPU=<Lumiere checkout> linux/build-kernel.sh   with the Lumiere GPU's driver as a module (gpu/ghci-platform.patch on
#                                    Lumiere's drivers/linux-dri, gpu/Kconfig): $OUT/Image, $OUT/modules/
#                                    (OUT default: build/linux-gpu here)
#
# LEGEND64: the legend64 checkout (default: the one this is in); LEGEND64_TOOLS: the one with
# linux/tools/root (the cross compiler, riscv64-linux-gnu-) and linux/dl (default: its main worktree).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
L=${LEGEND64:-$(cd "$here/../../.." && pwd)}
T=${LEGEND64_TOOLS:-$(cd "$(git -C "$L" rev-parse --path-format=absolute --git-common-dir)/.." && pwd)}
GPU=${GPU:-}; [ -z "$GPU" ] || GPU=$(cd "$GPU" && pwd)
OUT=${OUT:-$here/../build/linux${GPU:+-gpu}}; mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
KVER=6.18.64
src=$OUT/src/linux-$KVER build=$OUT/kbuild
export PATH=$T/linux/tools/root/usr/bin:$PATH
export LD_LIBRARY_PATH=$T/linux/tools/root/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
command -v riscv64-linux-gnu-gcc > /dev/null || { echo "no riscv64-linux-gnu-gcc in $T/linux/tools/root" >&2; exit 1; }

# the source: unpacked once, the patch applied once (a changed patch: remove $OUT/src to start again)
if [ ! -f "$src/.lowrisc-vc707.applied" ]; then
    tarball=
    for d in "$L/linux/dl" "$T/linux/dl"; do [ -f "$d/linux-$KVER.tar.xz" ] && { tarball=$d/linux-$KVER.tar.xz; break; }; done
    if [ -z "$tarball" ]; then
        mkdir -p "$L/linux/dl"; tarball=$L/linux/dl/linux-$KVER.tar.xz
        curl -fL -o "$tarball" "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$KVER.tar.xz"
    fi
    echo "== unpacking $tarball"
    rm -rf "$src"; mkdir -p "$OUT/src"; tar -C "$OUT/src" -xf "$tarball"
    patch -d "$src" -p1 --no-backup-if-mismatch -s < "$here/lowrisc-vc707-kernel.patch"
    cp "$here/lowrisc-vc707-kernel.patch" "$src/.lowrisc-vc707.applied"
elif ! cmp -s "$here/lowrisc-vc707-kernel.patch" "$src/.lowrisc-vc707.applied"; then
    echo "lowrisc-vc707-kernel.patch has changed since $src was made: remove $OUT/src and run again" >&2; exit 1
fi
# the drivers: copied every time, so that make sees their changes
cp "$here/lowrisc_sd.c" "$here/sdhci-lowrisc.c" "$src/drivers/mmc/host/"
cp "$here/lowrisc_con.c" "$src/drivers/video/console/"
cp "$here/lowrisc_fb.c" "$src/drivers/video/fbdev/"
cp "$L/linux/drivers/legend_eth.c" "$src/drivers/net/ethernet/legend/"
if [ -n "$GPU" ]; then  # Lumiere's driver, changed for a device of the system-on-chip, as drivers/gpu/drm/ghci
    g=$src/drivers/gpu/drm/ghci; rm -rf "$g"; mkdir -p "$g/hw"
    (cd "$GPU/drivers/linux-dri" && cp -r *.c *.h compat include Kbuild "$g/")
    patch -d "$g" -p1 --no-backup-if-mismatch -s < "$here/gpu/ghci-platform.patch"
    mv "$g/Kbuild" "$g/Makefile"; cp "$here/gpu/Kconfig" "$g/"
    for h in ghci_cmd.h ghci_frame.h ghci_layout.h ghci_packets.h ghci_regs.h; do cp "$GPU/include/$h" "$g/hw/"; done
    grep -q 'drm/ghci/Kconfig' "$src/drivers/gpu/drm/Kconfig" || echo 'source "drivers/gpu/drm/ghci/Kconfig"' >> "$src/drivers/gpu/drm/Kconfig"
    grep -q 'DRM_GHCI' "$src/drivers/gpu/drm/Makefile" || echo 'obj-$(CONFIG_DRM_GHCI) += ghci/' >> "$src/drivers/gpu/drm/Makefile"
fi

mk() { make -C "$src" O="$build" ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu- "$@"; }
mkdir -p "$build"
if [ ! -f "$build/.config" ] || [ "$here/lowrisc-vc707_defconfig" -nt "$build/.config" ]; then
    cp "$here/lowrisc-vc707_defconfig" "$build/.config"
    # the GPU kernel as the board runs it: the driver as a module, which can be unloaded even when held (ghci's reload),
    # debugfs (DRM's state under /sys/kernel/debug/dri) and the hardware random number generator framework
    [ -z "$GPU" ] || printf '%s\n' CONFIG_MODULES=y CONFIG_MODULE_UNLOAD=y CONFIG_MODULE_FORCE_UNLOAD=y CONFIG_DRM=y \
        CONFIG_DRM_GHCI=m CONFIG_DEBUG_FS=y CONFIG_HW_RANDOM=y >> "$build/.config"
    mk -s olddefconfig
fi
if [ "${1:-}" = menuconfig ]; then
    mk menuconfig; mk -s savedefconfig; cp "$build/defconfig" "$here/lowrisc-vc707_defconfig"
    echo "wrote $here/lowrisc-vc707_defconfig"; exit 0
fi
mk -j"$(nproc)" Image
cp "$build/arch/riscv/boot/Image" "$OUT/Image"; cp "$build/.config" "$OUT/kernel.config"
if [ -n "$GPU" ]; then
    mk -j"$(nproc)" modules; rm -rf "$OUT/modules"; mk -s modules_install INSTALL_MOD_PATH="$OUT/modules" INSTALL_MOD_STRIP=1
    echo "$OUT/modules: $(find "$OUT/modules" -name '*.ko' | wc -l) modules"
fi
# the kernel is loaded at 0x8020_0000 and the device tree at 0x8220_0000: its whole footprint must end below
end=$(awk '$3=="_end"{print $1}' "$build/System.map"); start=$(awk '$3=="_start"{print $1}' "$build/System.map")
top=$((0x80200000 + 0x$end - 0x$start))
printf '%s: %s, %d bytes; in memory 0x80200000 to 0x%x\n' "$OUT/Image" "$(cat "$build/include/generated/utsrelease.h" | cut -d'"' -f2)" "$(stat -c %s "$OUT/Image")" $top
[ $top -lt $((0x82200000)) ] || { echo "the kernel runs into the device tree at 0x82200000" >&2; exit 1; }
