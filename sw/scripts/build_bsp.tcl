# Generate + compile the PMU firmware, the FSBL and the standalone/lwIP BSP from the hardware
# XSA (classic xsct flow).
#   xsct sw/scripts/build_bsp.tcl <system.xsa> <out_dir> pmufw|fsbl|bsp|lscript
# (one xsct process per step: xsct terminates after `generate_app -compile`)
# Produces <out>/pmufw/executable.elf, <out>/fsbl/executable.elf,
# <out>/bsp/psu_cortexa53_0/{include,lib}, and <out>/lscript_template.ld.
set xsa [file normalize [lindex $argv 0]]
set out [file normalize [lindex $argv 1]]
set what [lindex $argv 2]
file mkdir $out
# xsct loses `puts` when stdout is redirected: log to a file, and fail loudly
set ::logf [open $out/bsp_steps.txt a]
proc log {m} { puts $::logf $m; flush $::logf; puts $m }
proc step {name body} {
    if {[catch {uplevel 1 $body} e]} { log "ERROR in $name: $e
$::errorInfo"; close $::logf; exit 1 }
    log "$name OK"
}

hsi::open_hw_design $xsa
set hw [hsi::current_hw_design]
set cpu psu_cortexa53_0

# ---------------------------------------------------------------- PMU firmware
if {$what eq "pmufw"} {
file delete -force $out/pmufw
step PMUFW { hsi::generate_app -hw $hw -os standalone -proc psu_pmu_0 -app zynqmp_pmufw -compile -sw pmufw -dir $out/pmufw }
}

# ---------------------------------------------------------------- FSBL (A53, 64 bit)
if {$what eq "fsbl"} {
file delete -force $out/fsbl
step FSBL { hsi::generate_app -hw $hw -os standalone -proc $cpu -app zynqmp_fsbl -compile -sw fsbl -dir $out/fsbl }
}

# ---------------------------------------------------------------- BSP (standalone + lwIP 2.2)
if {$what eq "bsp"} {
file delete -force $out/bsp
step SW_DESIGN { set sw [hsi::create_sw_design app_bsp -proc $cpu -os standalone] }
hsi::set_property CONFIG.stdin  psu_uart_1 [hsi::get_os]
hsi::set_property CONFIG.stdout psu_uart_1 [hsi::get_os]
hsi::add_library lwip220
set lib [hsi::get_libs lwip220]
step LWIP_CFG { foreach {k v} {
    api_mode               RAW_API
    no_sys_no_timers       true
    lwip_tcp               false
    tcp_queue_ooseq        0
    lwip_udp               true
    lwip_dhcp              true
    lwip_stats             true
    phy_link_speed         CONFIG_LINKSPEED_AUTODETECT
    n_rx_descriptors       512
    n_tx_descriptors       256
    mem_size               4194304
    memp_n_pbuf            1024
    memp_n_udp_pcb         8
    pbuf_pool_size         4096
    pbuf_pool_bufsize      1700
    ip_reassembly          1
    ip_frag                1
    ip_reass_max_pbufs     1024
    ip_frag_max_mtu        1500
    arp_table_size         16
} {
    hsi::set_property CONFIG.$k $v $lib
} }
# BSP compiled with full optimization (driver and lwIP fast paths)
# LWIP_ALLOW_MEM_FREE_FROM_OTHER_CONTEXT: the GEM adapter frees TX pbufs in its interrupt; in a
# NO_SYS build the lwIP heap is otherwise unprotected against that (heap corruption under load).
step BSP_FLAGS { hsi::set_property -name CONFIG.extra_compiler_flags -value "-g -O3 -Wall -Wextra -fno-tree-loop-distribute-patterns -DLWIP_ALLOW_MEM_FREE_FROM_OTHER_CONTEXT=1" -objects [hsi::get_sw_processor] }
step BSP { hsi::generate_bsp -dir $out/bsp -compile }
}

# ---------------------------------------------------------------- linker script template
if {$what eq "lscript"} {
file delete -force $out/tmpl
step LSCRIPT {
    hsi::generate_app -hw $hw -os standalone -proc $cpu -app empty_application -sw tmpl_sw -dir $out/tmpl
    file copy -force $out/tmpl/lscript.ld $out/lscript_template.ld
}
}
close $::logf
exit 0
