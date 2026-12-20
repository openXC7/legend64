# More timing optimisation on a routed design, with the router's clean-up (ROUTE) between.
# usage: post.tcl <route.dcp> <1|2: which list of steps>
lassign $argv dcp which
set steps {AggressiveExplore AlternateReplication AggressiveExplore AggressiveFanoutOpt AggressiveExplore ROUTE AggressiveExplore AlternateReplication AggressiveExplore AggressiveExplore AggressiveExplore AggressiveExplore}
if {$which == 2} {set steps {ROUTE AggressiveExplore AggressiveFanoutOpt AggressiveExplore ROUTE AggressiveExplore AlternateFlowWithRetiming AggressiveExplore ROUTE AggressiveExplore AggressiveExplore AggressiveExplore AggressiveExplore AggressiveExplore}}
set_param general.maxThreads 6
open_checkpoint $dcp
proc wns {} {get_property SLACK [get_timing_paths -max_paths 1 -setup]}
puts "PERIOD [get_property PERIOD [get_clocks main_clkout0]]"
foreach d $steps {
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
