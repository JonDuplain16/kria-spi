# Synthesis, implementation, bitstream, sign-off and hardware export of the open project.
# Sourced by build_hw.tcl (fresh scripted project) and impl_hw.tcl (the project as edited in
# the GUI). Needs $root and $out. Writes $out/system.bit, system.xsa, psu_init.tcl, SIGNOFF.txt.
reset_run synth_1
launch_runs synth_1 -jobs 8
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} { error "synthesis failed (see $out/kria_net_spi.runs/synth_1/runme.log)" }
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { error "implementation failed (see $out/kria_net_spi.runs/impl_1/runme.log)" }

open_run impl_1
set NSPI [llength [get_ports -quiet -regexp {spi[0-9]+_sclk}]]
source $root/hw/scripts/signoff.tcl

file copy -force [get_property DIRECTORY [get_runs impl_1]]/system_wrapper.bit $out/system.bit
write_hw_platform -fixed -include_bit -force $out/system.xsa
# PS init script (reference; the JTAG loader runs the FSBL instead)
file copy -force [lindex [glob $out/kria_net_spi.gen/sources_1/bd/system/ip/*/psu_init.tcl] 0] $out/psu_init.tcl
puts "BUILD DONE: $out/system.xsa"
# A timing violation always stops the build. The other sign-off checks describe the base
# design (one clock, SPI pin skew ...): with HW_SIGNOFF_WARN set they are reported only.
if {$timing_fail} { error "timing not met, see $out/SIGNOFF.txt and $out/reports/timing_summary.rpt" }
if {$fail && ![info exists env(HW_SIGNOFF_WARN)]} { error "sign-off failed, see $out/SIGNOFF.txt" }
if {$fail} { puts "SIGNOFF: checks failed (reported only, HW_SIGNOFF_WARN is set), see $out/SIGNOFF.txt" }
