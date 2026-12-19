#!/bin/bash
# Wally's configuration for legend64's system on the VC707: config/rv64gc of the cvw checkout with the reset
# vector and the memory map of legend64_soc, and adrdecs.sv with the size limits of four I/O regions taken off
# (they stand for this system's devices, which are read and written at every size). Nothing else is changed.
#   mkconfig.sh <cvw checkout> <out dir>
set -e
cvw=$1; out=$2; mkdir -p $out
set_param() { grep -q "^localparam .*\b$1 *=" $out/config.vh || { echo "no $1" >&2; exit 1; }
              sed -i -E "s|^(localparam .*\b$1 *=)[^;]*;|\1 $2;|" $out/config.vh; }
cp $cvw/config/rv64gc/config.vh $out/config.vh
set_param RESET_VECTOR         "64'h0000000000010000"
set_param BOOTROM_SUPPORTED    0
set_param UNCORE_RAM_BASE      "64'h00010000"     # the boot memory (the monitor), 64 KiB
set_param UNCORE_RAM_RANGE     "64'h0000FFFF"
set_param EXT_MEM_SUPPORTED    1                  # main memory, 1 GiB
set_param EXT_MEM_BASE         "64'h80000000"
set_param EXT_MEM_RANGE        "64'h3FFFFFFF"
set_param GPIO_BASE            "64'h20000000"     # board registers and the Ethernet MAC
set_param GPIO_RANGE           "64'h1FFFFFFF"
set_param SPI_BASE             "64'h40000000"     # the register port: memory controller, SD host, display
set_param SPI_RANGE            "64'h00FFFFFF"
set_param PWM_BASE             "64'h60000000"     # the configuration flash
set_param PWM_RANGE            "64'h07FFFFFF"
# the last 2 MiB of main memory are not cached by Wally: the boot monitor's packet memory (NET_BASE), which the
# Ethernet MAC reads and writes behind the core's back. legend_cache keeps the two coherent; Wally's own data
# cache, in front of it, knows nothing of the MAC. A device tree for Wally must leave these 2 MiB out of memory.
set_param EXT_IO_SUPPORTED     1
set_param EXT_IO_BASE          "64'hBFE00000"
set_param EXT_IO_RANGE         "64'h001FFFFF"
# WALLY_SET="NAME=value ...": any other parameters, for trials (e.g. "PMP_ENTRIES=32'd0 SVADU_SUPPORTED=0")
for kv in $WALLY_SET; do set_param "${kv%%=*}" "${kv#*=}"; done
sed -E '/adrdec .*(gpiodec|spidec|pwmdec)\(/ s/SIZE_W, Sel/SUPPORTED_SIZE, Sel/' $cvw/src/mmu/adrdecs.sv > $out/adrdecs.sv
[ $(diff $cvw/src/mmu/adrdecs.sv $out/adrdecs.sv | grep -c '^>') = 3 ]
diff $cvw/config/rv64gc/config.vh $out/config.vh | grep '^>' | wc -l
