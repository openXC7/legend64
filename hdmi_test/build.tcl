# See LICENSE for license details.
# The HDMI test card's bitstream (Vivado 2020.2), a few minutes:
#   vivado -mode batch -source build.tcl -tclargs <output directory with card.mem, palette.mem and detail.mem> [threads]
set here [file normalize [file dirname [info script]]]
set brd  [file normalize $here/..]
lassign $argv out threads
if {$threads ne ""} {set_param general.maxThreads $threads}
create_project -in_memory -part xc7vx485tffg1761-2
read_verilog -sv [list $here/hdmi_test_top.sv $brd/src/hdmi_adv7511.sv]
read_xdc -unmanaged $here/hdmi_test.xdc
read_xdc -unmanaged $brd/constraint/hdmi.xdc
synth_design -top hdmi_test_top -part xc7vx485tffg1761-2 -verilog_define SYNTHESIS \
    -generic CARD_MEM=$out/card.mem -generic PAL_MEM=$out/palette.mem -generic DET_MEM=$out/detail.mem
puts "STAGE synth done"
opt_design
place_design
route_design
report_utilization -file $out/util.rpt
report_timing_summary -file $out/timing.rpt -max_paths 10
report_clocks -file $out/clocks.rpt
puts "STAGE route done WNS=[get_property SLACK [get_timing_paths -max_paths 1 -setup]] WHS=[get_property SLACK [get_timing_paths -max_paths 1 -hold]]"
write_bitstream -force $out/hdmi_test.bit
puts "STAGE bitstream done"
