# Build the EXISTING project (build/hw/kria_net_spi.xpr) as it is, including everything you
# changed in the Vivado GUI: validate + save the block design, regenerate, synthesize,
# implement, bitstream, sign-off, export system.xsa.
#   vivado -mode batch -source hw/scripts/impl_hw.tcl          (build.bat impl)
# It also saves the block design as hw/bd/system_bd.tcl, so later scripted builds
# ("build.bat hw", "build.bat all", a fresh checkout) rebuild YOUR design, not the base one.
set root [file normalize [file dirname [info script]]/../..]
set out [expr {[info exists env(HW_OUT)] ? [file normalize $env(HW_OUT)] : "$root/build/hw"}]
if {![file exists $out/kria_net_spi.xpr]} { error "no project yet: run build.bat hw first" }
open_project $out/kria_net_spi.xpr
update_ip_catalog -rebuild
set bdf [get_files system.bd]
open_bd_design $bdf
# custom IP repackaged since the project was made (build.bat ip): take the new version
set stale [get_ips -quiet -filter {IS_LOCKED == 1 || UPGRADE_VERSIONS != ""}]
if {[llength $stale]} { puts "IMPL: upgrading IP: $stale"; upgrade_ip $stale }
validate_bd_design
save_bd_design
file mkdir $root/hw/bd
write_bd_tcl -force -no_ip_version $root/hw/bd/system_bd.tcl
puts "IMPL: block design saved to hw/bd/system_bd.tcl"
generate_target all $bdf
make_wrapper -files $bdf -top
update_compile_order -fileset sources_1
file mkdir $out/reports
source $root/hw/scripts/run_impl.tcl
