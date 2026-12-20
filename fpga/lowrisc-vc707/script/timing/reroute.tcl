# An optimised layout, its wiring taken out, routed again and optimised again.
# usage: reroute.tcl <route.dcp> <route directive> <margin while routing, ns> <1: optimise the placement first>
lassign $argv dcp route margin pp
set_param general.maxThreads 6
open_checkpoint $dcp
proc wns {} {get_property SLACK [get_timing_paths -max_paths 1 -setup]}
puts "PERIOD [get_property PERIOD [get_clocks main_clkout0]]"
route_design -unroute
if {$pp} {place_design -post_place_opt; phys_opt_design -directive AggressiveExplore}
puts "STAGE unrouted WNS=[wns]"
if {$margin > 0} {set_clock_uncertainty -setup $margin [get_clocks main_clkout0]}
route_design -directive $route
if {$margin > 0} {set_clock_uncertainty -setup 0 [get_clocks main_clkout0]}
puts "STAGE reroute WNS=[wns]"
foreach d {ROUTE AggressiveExplore AggressiveFanoutOpt AggressiveExplore ROUTE AggressiveExplore AlternateFlowWithRetiming AggressiveExplore ROUTE AggressiveExplore AggressiveExplore AggressiveExplore AggressiveExplore AggressiveExplore} {
    if {[wns] >= 0} break
    if {[catch {if {$d eq "ROUTE"} {route_design -tns_cleanup} else {phys_opt_design -directive $d}} e]} {puts "SKIPPED $d: $e"}
    puts "STAGE $d WNS=[wns]"
}
write_checkpoint -force route.dcp
report_timing_summary -file timing.rpt -max_paths 10
report_route_status -file route_status.rpt
set w [wns]; set h [get_property SLACK [get_timing_paths -max_paths 1 -hold]]
puts "STAGE final WNS=$w WHS=$h"
if {$w >= 0 && $h >= 0} {write_bitstream -force chip_top.bit; puts "STAGE bitstream done"}
