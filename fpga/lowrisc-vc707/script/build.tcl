# See LICENSE for license details.
# Synthesise, place, route and write the bitstream for legend64 with lowRISC's SD host on the VC707 (from
# legend64's fpga/scripts/build.tcl; Vivado 2020.2).
# usage: vivado -mode batch -source build.tcl -tclargs <legend64 checkout> <out_dir> <sys_div> <clk_hz> <build_id_hex> [mig|litedram]
#        [cache_lines_log2 (10 = 64 KiB)] [tlb_entries (8)] [threads (8)] [tx_ifg bytes (12)]
#        [sync (0): 1 puts the core on the LiteDRAM controller's own clock]
# This board's sources are found from this script's place (fpga/lowrisc-vc707 in the legend64 checkout).
set brd [file normalize [file dirname [info script]]/..]
lassign $argv root out sys_div clk_hz build_id ddr cache_log2 tlb_entries threads tx_ifg sync
if {$tx_ifg eq ""} {set tx_ifg 12}
if {$sync eq ""} {set sync 0}
if {$ddr eq ""} {set ddr mig}
if {$cache_log2 eq ""} {set cache_log2 10}
if {$tlb_entries eq ""} {set tlb_entries 8}
if {$threads ne ""} {set_param general.maxThreads $threads}
set litedram [expr {$ddr eq "litedram"}]
set eth $root/third_party/synthgui/projects/vc707_ethmin-src
# From the environment, for a build from a worktree or for another clock: the Ethernet sources' directory
# (LEGEND_ETH), a LiteDRAM core generated for the clock (LEGEND_LITEDRAM, default fpga/litedram/build), the boot
# monitor built against it (LEGEND_BOOT_HEX), DUAL_ISSUE (LEGEND_DUAL, default 0) and the SD card slot
# (LEGEND_SD, default 1; 0 builds without it), and the vector extension (LEGEND_RVV, default 0).
if {[info exists ::env(LEGEND_ETH)]} {set eth $::env(LEGEND_ETH)}
set ldir $root/fpga/litedram/build
if {[info exists ::env(LEGEND_LITEDRAM)]} {set ldir $::env(LEGEND_LITEDRAM)}
set boothex $root/build/fpga/boot.hex
if {[info exists ::env(LEGEND_BOOT_HEX)]} {set boothex $::env(LEGEND_BOOT_HEX)}
set dual 0
if {[info exists ::env(LEGEND_DUAL)]} {set dual $::env(LEGEND_DUAL)}
set rvv 0
if {[info exists ::env(LEGEND_RVV)]} {set rvv $::env(LEGEND_RVV)}
set sdcard 1
if {[info exists ::env(LEGEND_SD)]} {set sdcard $::env(LEGEND_SD)}
# (the MAC's transmit side is this repository's corrected copy: the one there counts the
# inter-frame gap only once after reset, and sends every later frame one byte behind the last)
file mkdir $out
create_project -in_memory -part xc7vx485tffg1761-2
# the VC707 board, 1.4 in Vivado 2020.x; the newest this Vivado knows (2017.2 has 1.3)
set_property board_part [lindex [lsort -dictionary [get_board_parts -quiet xilinx.com:vc707:part0:*]] end] [current_project]

# the core: legend64, or (LEGEND_CORE=wally, CVW=<cvw checkout>) Wally in its place (wally/legend64_wally.sv)
set core_src [list $root/rtl/legend64.sv $root/rtl/legend64_rvc.sv $root/rtl/legend64_fpu.sv $root/rtl/legend64_vec.sv]
# (a legend64 checkout with the bit-manipulation unit has one file more)
if {[file exists $root/rtl/legend64_bm.sv]} {lappend core_src $root/rtl/legend64_bm.sv}
set core_inc {}
if {[info exists ::env(LEGEND_CORE)] && $::env(LEGEND_CORE) eq "wally"} {
    set cvw $::env(CVW)
    # its configuration (wally/mkconfig.sh): WALLY_CONFIG, or wally/config
    set wcfg $brd/wally/config
    if {[info exists ::env(WALLY_CONFIG)]} {set wcfg $::env(WALLY_CONFIG)}
    set core_src [list $cvw/src/cvw.sv $brd/wally/legend64_wally.sv $wcfg/adrdecs.sv]
    foreach f [lsort [exec find $cvw/src -name *.sv]] {
        if {[string match */uncore/* $f] || [string match */rvvi/* $f] || [string match */cvw.sv $f] ||
            [string match */adrdecs.sv $f] || [string match */wallypipelinedsoc.sv $f]} continue
        lappend core_src $f
    }
    set core_inc [list $wcfg $cvw/config/shared]
}
read_verilog -sv $core_src
read_verilog -sv [list \
    $root/fpga/rtl/legend_uart16550.sv $root/fpga/rtl/legend_plic.sv $root/fpga/rtl/legend_eth.sv $root/fpga/rtl/legend_mdio.sv \
    $root/fpga/rtl/legend_ram.sv $root/fpga/rtl/legend_cache.sv $root/fpga/rtl/mig_line_adapter.sv $root/fpga/rtl/litedram_line_adapter.sv \
    $root/fpga/rtl/legend64_soc.sv $brd/src/chip_top.sv $root/fpga/rtl/legend_sgmii.sv \
    $root/fpga/rtl/legend_flash.sv $root/fpga/rtl/legend_reconfig.sv \
    $brd/src/sd_periph.sv $brd/src/sdhci_regs.sv $brd/src/sd_data_serial_host.sv $brd/src/sd_top.sv \
    $brd/src/video_periph.sv $brd/src/hdmi_adv7511.sv $brd/src/fb_ddr.sv $brd/src/ddr_share.sv \
    $eth/eth_mac_1g.sv $eth/axis_gmii_rx.sv $root/fpga/third_party/verilog-ethernet/axis_gmii_tx.sv $eth/rgmii_lfsr.sv]
read_verilog [list $eth/liteeth_sgmii_phy.v $brd/src/sd_cmd_serial_host.v $brd/src/sd_crc_7.v $brd/src/sd_crc_16.v $brd/src/fstore2.v]
if {$litedram} {
    read_verilog $ldir/gateware/litedram_core.v
    read_xdc $root/fpga/litedram/vc707_ddr3_pins.xdc
} else {
    read_ip $root/build/fpga/ip/ddr3_mig/ddr3_mig.xci
    set_property generate_synth_checkpoint false [get_files ddr3_mig.xci]
    generate_target all [get_ips ddr3_mig]
}
read_xdc -unmanaged $root/fpga/legend64_vc707.xdc
set_property PROCESSING_ORDER LATE [get_files legend64_vc707.xdc]
read_xdc -unmanaged $brd/constraint/sd.xdc
set_property PROCESSING_ORDER LATE [get_files sd.xdc]
read_xdc -unmanaged $brd/constraint/hdmi.xdc
set_property PROCESSING_ORDER LATE [get_files hdmi.xdc]

# LEGEND_BM=1: the core with its bit-manipulation unit (a legend64 checkout that has rtl/legend64_bm.sv)
set bmdef {}
if {[info exists ::env(LEGEND_BM)] && $::env(LEGEND_BM) eq "1"} {set bmdef [list -verilog_define LEGEND_BITMANIP]}
# LEGEND_PIX="<divclk> <mult> <div> <hz>": the HDMI pixel clock's MMCM (chip_top's PIX_*), 148.5 MHz if not given
if {[info exists ::env(LEGEND_PIX)] && [llength $::env(LEGEND_PIX)] == 4} {
    lassign $::env(LEGEND_PIX) pdc pm pd phz
    lappend bmdef -generic PIX_DIVCLK=$pdc -generic PIX_MULT=$pm -generic PIX_DIV=$pd -generic PIX_HZ=$phz
}
# For timing work: LEGEND_BM=none builds the core without that unit; LEGEND_GENERICS="NAME=value ...": more of chip_top's
# parameters; LEGEND_SYNTH: more arguments to synth_design; LEGEND_SYNTH_ONLY=1 stops after synthesis;
# LEGEND_MARGIN=<ns>: the core's clock is placed as if its period were that much shorter, and routed at its own.
proc envor {n d} {if {[info exists ::env($n)]} {return $::env($n)}; return $d}
if {[envor LEGEND_BM 0] eq "none"} {lappend bmdef -verilog_define LEGEND_NO_BITMANIP}
foreach g [envor LEGEND_GENERICS ""] {lappend bmdef -generic $g}
# LEGEND_GPU=gfx or compute (or a directory with an atg_config.vh in it): with the Lumiere GPU (src/gpu_periph.sv) in that
# form, from the checkout LEGEND_LUMIERE (see README for the version)
# LEGEND_GPU_SV: names of its files to read as SystemVerilog, or all (Vivado 2017.2 needs that, for their $clog2)
set gpu_inc {}
if {[envor LEGEND_GPU 0] ne "0"} {
    set gcfg $::env(LEGEND_GPU); if {![file exists $gcfg/atg_config.vh]} {set gcfg $brd/gpu/$gcfg}
    set lum [envor LEGEND_LUMIERE $brd/build/lumiere/src]
    if {![file exists $gcfg/atg_config.vh] || ![file exists $lum/rtl/gpu/top/atg_top.v]} {error "LEGEND_GPU: no $gcfg/atg_config.vh or no GPU in $lum"}
    foreach f [lsort [exec find $lum/rtl -name *.v]] {
        if {![string match */rtl/bsp/generic/* $f] && ![string match */rtl/bsp/pcie/* $f]} {
            if {[envor LEGEND_GPU_SV ""] eq "all" || [file tail $f] in [envor LEGEND_GPU_SV ""]} {read_verilog -sv $f} else {read_verilog $f}}
    }
    read_verilog -sv [list $brd/src/gpu_periph.sv $brd/src/gpu_bridge.sv]
    # (this form's settings first: the checkout may have a header of its own from its own build)
    set gpu_inc [list $gcfg $lum/include]
    lappend bmdef -verilog_define LEGEND_GPU -generic GPU_FW=$lum/fw/cp/images/atg1-cp-kc705
}
set margin [envor LEGEND_MARGIN 0]
synth_design {*}$bmdef {*}[envor LEGEND_SYNTH ""] -top chip_top -include_dirs [concat $core_inc $gpu_inc [list $brd/src]] -part xc7vx485tffg1761-2 -verilog_define SYNTHESIS \
    -generic LITEDRAM=1'b$litedram -generic SYS_DIV=$sys_div -generic CLK_HZ=$clk_hz -generic BUILD_ID=32'h$build_id \
    -generic BOOT_HEX=$boothex -generic DUAL_ISSUE=$dual -generic RVV=1'b$rvv -generic SDCARD=1'b$sdcard -generic CACHE_LINES_LOG2=$cache_log2 -generic TLB_ENTRIES=$tlb_entries -generic TX_IFG=$tx_ifg -generic SYNC_CLK=1'b$sync
write_checkpoint -force $out/synth.dcp
report_utilization -file $out/util_synth.rpt
report_timing_summary -file $out/timing_synth.rpt -max_paths 5
puts "STAGE synth done"
if {[envor LEGEND_SYNTH_ONLY 0]} {exit}

opt_design -directive Explore
if {$margin > 0} {set_clock_uncertainty -setup $margin [get_clocks main_clkout0]}
place_design -directive ExtraTimingOpt
phys_opt_design -directive AggressiveExplore
if {$margin > 0} {set_clock_uncertainty -setup 0 [get_clocks main_clkout0]}
write_checkpoint -force $out/place.dcp
route_design -directive Explore
phys_opt_design -directive AggressiveExplore
write_checkpoint -force $out/route.dcp
report_utilization -hierarchical -file $out/util_hier.rpt
report_utilization -file $out/util.rpt
report_timing_summary -file $out/timing.rpt -max_paths 10
report_clocks -file $out/clocks.rpt
report_cdc -file $out/cdc.rpt
puts "STAGE route done WNS=[get_property SLACK [get_timing_paths -max_paths 1 -setup]] WHS=[get_property SLACK [get_timing_paths -max_paths 1 -hold]]"
write_bitstream -force $out/chip_top.bit
puts "STAGE bitstream done"
