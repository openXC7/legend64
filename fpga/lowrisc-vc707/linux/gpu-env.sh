# . gpu-env.sh: programs started from this shell use the Lumiere GPU's Mesa (/opt/ghci-mesa) instead of the system's
P=/opt/ghci-mesa
export LD_LIBRARY_PATH=$P/lib VK_DRIVER_FILES=$P/share/vulkan/icd.d/ghci_icd.riscv64.json DRIRC_CONFIGDIR=$P/share/drirc.d
export __EGL_VENDOR_LIBRARY_FILENAMES=$P/share/glvnd/egl_vendor.d/50_mesa.json __GLX_VENDOR_LIBRARY_NAME=mesa
export LIBGL_DRIVERS_PATH=$P/lib/dri GBM_BACKENDS_PATH=$P/lib/gbm MESA_LOADER_DRIVER_OVERRIDE=zink
