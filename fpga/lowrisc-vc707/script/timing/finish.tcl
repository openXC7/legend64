# A layout a few picoseconds short: one kind of move at a time, at 0.030 ns less than the period so that
# the tool does not stop at zero. usage: finish.tcl <route.dcp>
lassign $argv dcp; set_param general.maxThreads 6; open_checkpoint $dcp
proc wns {} {get_property SLACK [get_timing_paths -max_paths 1 -setup]}
set_clock_uncertainty -setup 0.030 [get_clocks main_clkout0]
foreach o {-critical_pin_opt -routing_opt -placement_opt -rewire_opt -slr_crossing_opt -critical_cell_opt -routing_opt -clock_opt -placement_opt -critical_pin_opt} {
  catch {phys_opt_design $o} e; puts "STAGE $o WNS(with 0.030)=[wns]"; if {[wns] >= 0} break }
set_clock_uncertainty -setup 0 [get_clocks main_clkout0]
puts "PERIOD [get_property PERIOD [get_clocks main_clkout0]]"
write_checkpoint -force route.dcp; report_timing_summary -file timing.rpt -max_paths 10; report_route_status -file route_status.rpt
set w [wns]; set h [get_property SLACK [get_timing_paths -max_paths 1 -hold]]; puts "STAGE final WNS=$w WHS=$h"
if {$w >= 0 && $h >= 0} {write_bitstream -force chip_top.bit; puts "STAGE bitstream done"}
