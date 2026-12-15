# Load and run over JTAG (nothing is written to flash).
#   xsct tools/jtag_run.tcl <dir>     dir holds system.bit, pmufw.elf, fsbl.elf, app.elf
#                                    (build/out after a build, or prebuilt/)
# The KR260 boot mode is hard-wired to QSPI, so the sequence first switches the boot mode
# to JTAG in the CSU register and resets the PS (AMD's documented Kria bare-metal flow):
#   boot mode -> JTAG, system reset, bitstream, PMU firmware, FSBL (runs psu_init), app.
# A power cycle (or the reset button) returns the board to its normal QSPI boot.
set root [file normalize [file dirname [info script]]/..]
set dir  [file normalize [expr {[llength $argv] ? [lindex $argv 0] : "$root/build/out"}]]
foreach f {system.bit pmufw.elf fsbl.elf app.elf} {
    if {![file exists $dir/$f]} { puts "ERROR: $dir/$f not found"; exit 1 }
}
proc wait_for_target {filter} {
    for {set i 0} {$i < 40} {incr i} {
        if {![catch {targets -set -nocase -filter $filter}]} { return }
        after 250
    }
    error "JTAG target '$filter' not found"
}
connect
wait_for_target {name =~ "PSU"}
mwr -force 0xffca0010 0x0          ;# CSU multiboot = 0
mwr -force 0xff5e0200 0x0100       ;# CRL_APB BOOT_MODE_USER: JTAG, use_alt
rst -system
after 2000
wait_for_target {name =~ "PSU"}
fpga -file $dir/system.bit
mwr -force 0xffca0038 0x1FF        ;# CSU jtag_sec: make the PMU MicroBlaze visible
after 500
wait_for_target {name =~ "MicroBlaze PMU"}
dow $dir/pmufw.elf
con
after 500
wait_for_target {name =~ "Cortex-A53 #0"}
rst -processor -clear-registers
dow $dir/fsbl.elf
con
after 8000                         ;# FSBL: psu_init (DDR training, clocks, MIO), then it idles in JTAG mode
stop
dow $dir/app.elf
after 500
con
puts "RUNNING $dir/app.elf"
disconnect
exit 0
