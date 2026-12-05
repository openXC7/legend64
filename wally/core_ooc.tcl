# Wally as legend64 (legend64_wally.sv) alone, out of context on the VC707's part: area, timing, and where the
# long paths are.
# usage (in an empty directory): vivado -mode batch -source core_ooc.tcl -tclargs <cvw checkout> <clock period, ns> [config dir]
# Writes util*.rpt, timing_*.rpt, paths_route.rpt, levels.rpt (logic levels of the worst paths) and classes.txt:
# the failing paths to each endpoint (the worst to each, up to 20000), grouped by the units they start and end in.
set here [file normalize [file dirname [info script]]]
lassign $argv cvw period cfg
if {$cfg eq ""} {set cfg $here/config}
set_param general.maxThreads 8
create_project -in_memory -part xc7vx485tffg1761-2
set src {}
foreach f [exec find $cvw/src -name *.sv] {
    if {[string match */uncore/* $f] || [string match */rvvi/* $f] || [string match */cvw.sv $f] ||
        [string match */adrdecs.sv $f] || [string match */wallypipelinedsoc.sv $f]} continue
    lappend src $f
}
read_verilog -sv [concat [list $cvw/src/cvw.sv $here/legend64_wally.sv $cfg/adrdecs.sv] [lsort $src]]
synth_design -top legend64 -part xc7vx485tffg1761-2 -verilog_define SYNTHESIS -mode out_of_context \
    -include_dirs [list $cfg $cvw/config/shared]
create_clock -name clk -period $period [get_ports clk]
opt_design -directive Explore
report_utilization -file util.rpt
report_utilization -hierarchical -hierarchical_depth 4 -file util_hier.rpt
report_timing_summary -file timing_synth.rpt
puts "STAGE synth WNS=[get_property SLACK [get_timing_paths -max_paths 1 -setup]]"

# the unit a pin is in: the first three levels of its name below the core
proc unit {pin} {
    set p [split [get_property NAME $pin] /]
    if {[lindex $p 0] eq "core"} {set p [lrange $p 1 end]}
    return [join [lrange $p 0 [expr {min(2, [llength $p] - 2)}]] /]
}
proc classes {file} {
    set f [open $file w]
    array set n {}; array set w {}; array set lv {}
    foreach p [get_timing_paths -setup -max_paths 20000 -nworst 1 -slack_lesser_than 0] {
        set k "[unit [get_property STARTPOINT_PIN $p]] -> [unit [get_property ENDPOINT_PIN $p]]"
        set s [get_property SLACK $p]
        if {![info exists n($k)]} {set n($k) 0; set w($k) $s; set lv($k) [get_property LOGIC_LEVELS $p]}
        incr n($k)
        if {$s < $w($k)} {set w($k) $s; set lv($k) [get_property LOGIC_LEVELS $p]}
    }
    set rows {}
    foreach k [array names n] {lappend rows [list $w($k) $n($k) $lv($k) $k]}
    puts $f "worst slack  endpoints  levels  from -> to"
    foreach r [lsort -real -index 0 $rows] {puts $f [format "%9.3f  %8d  %6d  %s" {*}$r]}
    close $f
}
classes classes_synth.txt
place_design -directive ExtraTimingOpt
phys_opt_design -directive AggressiveExplore
route_design -directive Explore
phys_opt_design -directive AggressiveExplore
write_checkpoint -force route.dcp
report_timing_summary -file timing_route.rpt
report_timing -max_paths 20 -nworst 1 -file paths_route.rpt
report_design_analysis -logic_level_distribution -logic_level_dist_paths 5000 -file levels.rpt
classes classes.txt
puts "STAGE route WNS=[get_property SLACK [get_timing_paths -max_paths 1 -setup]]"
