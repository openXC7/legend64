# place and route, the placement at a shorter period than the clock's.
# usage: place.tcl <synth.dcp> <place directive> <route directive> <margin ns> <phys_opt after route: most passes>
lassign $argv dcp place route margin passes
set_param general.maxThreads 6
open_checkpoint $dcp
proc wns {} {get_property SLACK [get_timing_paths -max_paths 1 -setup]}
puts "PERIOD [get_property PERIOD [get_clocks main_clkout0]]"
opt_design -directive Explore
if {$margin > 0} {set_clock_uncertainty -setup $margin [get_clocks main_clkout0]}
place_design -directive $place
phys_opt_design -directive AggressiveExplore
phys_opt_design -directive AlternateFlowWithRetiming
if {$margin > 0} {set_clock_uncertainty -setup 0 [get_clocks main_clkout0]}
puts "STAGE place WNS=[wns]"
route_design -directive $route
puts "STAGE route WNS=[wns]"
for {set i 0} {$i < $passes && [wns] < 0} {incr i} {
    set was [wns]; phys_opt_design -directive AggressiveExplore; puts "STAGE physopt$i WNS=[wns]"
    if {[wns] - $was < 0.01} break
}
write_checkpoint -force route.dcp
report_timing_summary -file timing.rpt -max_paths 10
report_route_status -file route_status.rpt
set w [wns]; set h [get_property SLACK [get_timing_paths -max_paths 1 -hold]]
puts "STAGE final WNS=$w WHS=$h"
if {$w >= 0 && $h >= 0} {write_bitstream -force chip_top.bit; puts "STAGE bitstream done"}
