#!/bin/bash
# See LICENSE for license details.
# Mesa with Lumiere's Vulkan driver and Zink (OpenGL, OpenGL ES, EGL, GLX), cross-built for the board:
#   LUMIERE=<Lumiere checkout> ROOT=<the board's root, as sysroot> linux/gpu/build-mesa.sh
#     -> $OUT/dest/opt/ghci-mesa (OUT default: build/mesa here); copy that to the board's /opt/ghci-mesa
# The release tarball is downloaded and checked as Lumiere's drivers/mesa/mesa.version says; Lumiere's patches for it
# are applied and its driver copied in (Lumiere's own Makefile links it), then mesa-26.3.1.patch. Needs, on the build
# host: riscv64-linux-gnu-gcc and -g++, meson, ninja, pkg-config, python3 with mako and yaml, curl; in ROOT: the
# development packages of libdrm, libx11, libxext, libxfixes, libxshmfence, libxxf86vm, libxrandr, libxcb, zlib, libexpat,
# libudev, libglvnd.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
LUM=$(cd "${LUMIERE:?LUMIERE=<Lumiere checkout>}" && pwd); ROOT=${ROOT:-/srv/nfs/fable64}
OUT=${OUT:-$here/../../build/mesa}; mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
M=$LUM/drivers/mesa; eval "$(sed -n 's/^\(MESA_[A-Z0-9_]*\) *:= *\(.*\)$/\1="\2"/p' "$M/mesa.version" | sed 's/\$(MESA_VERSION)/${MESA_VERSION}/')"
[ "$MESA_VERSION" = 26.3.1 ] || { echo "mesa-26.3.1.patch is for Mesa 26.3.1, and Lumiere asks for $MESA_VERSION" >&2; exit 1; }
tar=$OUT/dl/mesa-$MESA_VERSION.tar.xz; src=$OUT/mesa-$MESA_VERSION; obj=$OUT/obj
if [ ! -f "$tar" ]; then mkdir -p "$OUT/dl"; curl -fL --proto '=https' --retry 3 -o "$tar.part" "$MESA_URL"; mv "$tar.part" "$tar"; fi
echo "$MESA_SHA256  $tar" | sha256sum -c --quiet -
if [ ! -f "$src/.legend64-prepared" ]; then  # unpacked and patched once: remove $src to start again
    rm -rf "$src" "$obj"; tar -C "$OUT" -xJf "$tar"
    for p in $(ls "$M/patches/$MESA_VERSION"/*.patch 2>/dev/null | sort); do patch -d "$src" -p1 --forward --batch -s < "$p"; done
    cp -r "$M/ghci" "$src/src/ghci"; cp "$LUM/drivers/linux-dri/include/uapi/drm/ghci_drm.h" "$src/include/drm-uapi/"; cp -r "$LUM/include" "$src/include/ghci"
    patch -d "$src" -p1 --batch -s < "$here/mesa-26.3.1.patch"
    touch "$src/.legend64-prepared"
fi
sed "s#/srv/nfs/fable64#$ROOT#g" "$here/legend64.cross" > "$OUT/legend64.cross"
export PKG_CONFIG_SYSROOT_DIR=$ROOT PKG_CONFIG_LIBDIR=$ROOT/usr/lib/riscv64-linux-gnu/pkgconfig:$ROOT/usr/share/pkgconfig PKG_CONFIG_PATH=
[ -f "$obj/build.ninja" ] || meson setup "$obj" "$src" --cross-file="$OUT/legend64.cross" --prefix=/opt/ghci-mesa --libdir=lib --buildtype=release \
    -Dvulkan-drivers=ghci -Dgallium-drivers=zink -Dplatforms=x11 -Degl=enabled -Dgbm=enabled -Dglx=dri -Dglvnd=enabled -Dllvm=disabled \
    -Dvideo-codecs= -Dbuild-tests=false
ninja -C "$obj" -j"${JOBS:-$(nproc)}"
rm -rf "$OUT/dest"; DESTDIR=$OUT/dest meson install -C "$obj" --no-rebuild --strip > "$OUT/install.log"
echo "$OUT/dest/opt/ghci-mesa: $(find "$OUT/dest/opt/ghci-mesa" -name '*.so*' | wc -l) libraries"
