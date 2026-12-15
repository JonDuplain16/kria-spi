# Sign-off of the implemented design. Sourced by build_hw.tcl with impl_1 open ($out, $NSPI set);
# sets $fail and writes $out/SIGNOFF.txt + $out/reports/*.
report_timing_summary -max_paths 20 -report_unconstrained -check_timing_verbose -file $out/reports/timing_summary.rpt
report_utilization -hierarchical -file $out/reports/utilization_hier.rpt
report_utilization -file $out/reports/utilization.rpt
report_methodology -file $out/reports/methodology.rpt
report_drc -file $out/reports/drc.rpt
report_cdc -file $out/reports/cdc.rpt
report_clock_interaction -file $out/reports/clock_interaction.rpt
report_io -file $out/reports/io.rpt
report_power -file $out/reports/power.rpt

set so [open $out/SIGNOFF.txt w]
set fail 0
proc chk {so ok msg} { upvar fail fail; puts $so [format "%-4s %s" [expr {$ok ? "PASS" : "FAIL"}] $msg]; if {!$ok} { set fail 1 } }
set ts [report_timing_summary -no_detailed_paths -no_check_timing -return_string]
# Design Timing Summary row: WNS TNS fail total WHS THS fail total WPWS TPWS ...
if {![regexp {WPWS\(ns\)[^\n]*\n[ -]+\n\s*([-\d.]+)\s+([-\d.]+)\s+\d+\s+\d+\s+([-\d.]+)\s+([-\d.]+)\s+\d+\s+\d+\s+([-\d.]+)} \
        $ts -> wns tns whs ths wpws]} { error "cannot parse the timing summary" }
chk $so [expr {$wns >= 0 && $tns == 0}] "setup WNS = $wns ns, TNS = $tns"
chk $so [expr {$whs >= 0 && $ths == 0}] "hold  WHS = $whs ns, THS = $ths"
set timing_fail $fail
chk $so [expr {$wpws >= 0}] "pulse width WPWS = $wpws ns"
set clocks [get_clocks]
chk $so [expr {[llength $clocks] == 1}] "one clock domain: [join [get_property NAME $clocks] ,]"
# unconstrained endpoints (excluding the declared false paths)
set uc [llength [get_timing_paths -quiet -setup -max_paths 1000 -unique_pins -filter {EXCEPTION == "" && STARTPOINT_CLOCK == ""}]]
chk $so [expr {$uc == 0}] "no unconstrained timing paths ($uc found)"
# IOB packing of every SPI pin flop
set bad {}
foreach p [get_ports -regexp {spi[0-9]+_(sclk|mosi|cs|miso)}] {
    set dir [get_property DIRECTION $p]
    if {$dir eq "OUT"} {
        set ff [get_cells -of_objects [get_pins -leaf -of_objects [get_nets -of_objects [get_pins -of_objects [get_cells -of_objects [get_nets -of_objects $p]] -filter {DIRECTION == IN}]] -filter {DIRECTION == OUT}]]
    } else {
        set ff [get_cells -of_objects [get_pins -leaf -of_objects [get_nets -of_objects [get_pins -of_objects [get_cells -of_objects [get_nets -of_objects $p]] -filter {DIRECTION == OUT}]] -filter {DIRECTION == IN && REF_PIN_NAME == D}]]
    }
    set site [get_property SITE $ff]
    if {[llength $ff] != 1 || ![string match "*LOGIC*" $site]} { lappend bad "[get_property NAME $p]:$site" }
}
chk $so [expr {[llength $bad] == 0}] "all SPI pin flops in IOB (HDIOLOGIC) [join $bad { }]"
# clock-to-pad and skew of SPI outputs: per domain, and across all domains (lockstep)
set all_max {}; set all_min {}; set sclk_max {}; set sclk_min {}
for {set i 0} {$i < $NSPI} {incr i} {
    set dmax {}; set dmin {}
    foreach sig {sclk mosi cs} {
        # data arrival at the pad relative to the launching clock edge at the source (slow / fast corner)
        set tp [get_timing_paths -setup -to [get_ports spi${i}_$sig]]
        set hp [get_timing_paths -hold  -to [get_ports spi${i}_$sig]]
        set a [expr {10.0 - [get_property SLACK $tp]}]
        set b [get_property SLACK $hp]
        lappend dmax $a; lappend dmin $b
        if {$sig eq "sclk"} { lappend sclk_max $a; lappend sclk_min $b }
    }
    lappend all_max {*}$dmax; lappend all_min {*}$dmin
    set tco  [tcl::mathfunc::max {*}$dmax]
    set skew [expr {[tcl::mathfunc::max {*}$dmax] - [tcl::mathfunc::min {*}$dmax]}]
    set skewf [expr {[tcl::mathfunc::max {*}$dmin] - [tcl::mathfunc::min {*}$dmin]}]
    chk $so [expr {$tco < 10.0 && $skew < 0.5 && $skewf < 0.5}] \
        [format "spi%d: clock-to-pad %.3f ns max (< 10), SCLK/MOSI/CS skew %.3f ns (slow corner) %.3f ns (fast corner)" $i $tco $skew $skewf]
}
set gskew  [expr {[tcl::mathfunc::max {*}$all_max] - [tcl::mathfunc::min {*}$all_max]}]
set gskewf [expr {[tcl::mathfunc::max {*}$all_min] - [tcl::mathfunc::min {*}$all_min]}]
set cskew  [expr {[tcl::mathfunc::max {*}$sclk_max] - [tcl::mathfunc::min {*}$sclk_max]}]
chk $so [expr {$gskew < 0.5 && $gskewf < 0.5}] \
    [format "lockstep: skew across all SPI outputs of all %d domains %.3f ns (slow) %.3f ns (fast); SCLK-to-SCLK %.3f ns" $NSPI $gskew $gskewf $cskew]
puts $so [format "INFO clock-to-pad range over all SPI outputs: %.3f .. %.3f ns (fast corner min .. slow corner max)" \
    [tcl::mathfunc::min {*}$all_min] [tcl::mathfunc::max {*}$all_max]]
set nmeth [llength [get_methodology_violations -quiet -filter {SEVERITY == "Critical Warning"}]]
chk $so [expr {$nmeth == 0}] "methodology: $nmeth critical warnings"
set ndrc 0
catch {set ndrc [llength [get_drc_violations -quiet -filter {SEVERITY == "Critical Warning" || SEVERITY == "Error"}]]}
chk $so [expr {$ndrc == 0}] "DRC: $ndrc critical warnings"
# every top-level port placed on the intended package pin
set unplaced [get_ports -quiet -filter {PACKAGE_PIN == ""}]
chk $so [expr {[llength $unplaced] == 0}] "all [llength [get_ports]] ports have a package pin [join $unplaced { }]"
set util [report_utilization -return_string]
set luts ?; set brams ?
regexp {CLB LUTs\s*\|\s*(\d+)} $util -> luts
regexp {Block RAM Tile\s*\|\s*([\d.]+)} $util -> brams
puts $so "INFO utilization: $luts LUTs, $brams BRAM tiles"
puts $so [expr {$fail ? "SIGNOFF FAILED" : "SIGNOFF PASSED"}]
close $so
set fh [open $out/SIGNOFF.txt]; puts [read $fh]; close $fh
