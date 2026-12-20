# OpenGL by the Lumiere GPU

* `ghci-platform.patch`, `Kconfig`: Lumiere's Linux driver for 6.18 on this board.
* `mesa-26.3.1.patch`: on Mesa 26.3.1, after Lumiere's own patch and links (`src/drivers/mesa`): Zink's test for
  separate blend equations and its 24-bit depth format, the viewport when `vkCmdSetViewport` sets it without a count, and
  a cache of memory buffers in Lumiere's Vulkan driver (a frame that only clears: 414 ms before, 16 ms after).
* `legend64.cross`: Meson's cross file (the board's root, `/srv/nfs/fable64`, is the sysroot). Options:
  `--prefix=/opt/ghci-mesa --libdir=lib --buildtype=release -Dvulkan-drivers=ghci -Dgallium-drivers=zink
  -Dplatforms=x11 -Degl=enabled -Dgbm=enabled -Dglx=dri -Dglvnd=enabled -Dllvm=disabled -Dvideo-codecs=
  -Dbuild-tests=false`
* `../gpu-env.sh`: programs of a shell that has read it use that Mesa. `../gltest.c`: the test (`-s`: on the screen).
* `iotrace.c`: an `LD_PRELOAD` library that prints the GPU commands a program submits, decoded (`ops.h` is made from
  `GHCI_CMD_*` of `include/ghci_cmd.h`).
* `../demo`: OpenGL scenes in windows.
