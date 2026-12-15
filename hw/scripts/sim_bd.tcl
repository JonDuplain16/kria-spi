# Block-design level simulation (hw/sim/tb_bd.sv) of the built project, in xsim.
#   vivado -mode batch -source hw/scripts/sim_bd.tcl        (after build.bat hw)
# The PS is AMD's Zynq MPSoC verification IP; everything else is the generated design.
set root [file normalize [file dirname [info script]]/../..]
set out [expr {[info exists env(HW_OUT)] ? [file normalize $env(HW_OUT)] : "$root/build/hw"}]
open_project $out/kria_net_spi.xpr
set fs [get_filesets sim_1]
foreach f [list $root/hw/sim/sim_models.sv $root/hw/sim/tb_bd.sv] {
    if {[llength [get_files -quiet -of_objects $fs [file tail $f]]] == 0} { add_files -fileset sim_1 -norecurse $f }
}
set_property top tb_bd $fs
set_property top_lib xil_defaultlib $fs
set_property -name {xsim.simulate.runtime} -value {all} -objects $fs
set_property -name {xsim.simulate.log_all_signals} -value {false} -objects $fs
update_compile_order -fileset sim_1
# scripts only: the batch files are run by the caller (build.bat simbd / hw/sim/run_sim.sh bd);
# launching xsim from a redirected batch Vivado is unreliable on Windows
launch_simulation -simset sim_1 -mode behavioral -scripts_only
puts "SIM SCRIPTS: $out/kria_net_spi.sim/sim_1/behav/xsim"
