# Package the custom RTL in ip_repo/ as Vivado IP (component.xml + GUI), so they appear in
# the IP catalog / block design "Add IP" list of any project that adds ip_repo/ as a repository.
#   vivado -mode batch -source hw/scripts/package_ips.tcl
set root [file normalize [file dirname [info script]]/../..]
set part xck26-sfvc784-2LV-c
set vendor jdlabs.local
set lib    ip

proc set_param_ui {core name display desc args} {
    set p [ipx::get_user_parameters $name -of_objects $core]
    set_property display_name $display $p
    set_property description  $desc    $p
    set hp [ipx::get_hdl_parameters $name -of_objects $core]
    foreach {k v} $args {
        switch $k {
            range { set_property value_validation_type range_long $p
                    set_property value_validation_range_minimum [lindex $v 0] $p
                    set_property value_validation_range_maximum [lindex $v 1] $p }
            list  { set_property value_validation_type list $p
                    set_property value_validation_list $v $p }
        }
    }
}

proc start_pkg {root part name top files} {
    set ipdir $root/ip_repo/$name
    file delete -force $ipdir/component.xml $ipdir/xgui
    create_project -force pkg_$name $root/build/pkg/$name -part $part
    add_files -norecurse $files
    set_property top $top [current_fileset]
    update_compile_order -fileset sources_1
    ipx::package_project -root_dir $ipdir -vendor $::vendor -library $::lib -taxonomy /UserIP -force
    return [ipx::current_core]
}

proc finish_pkg {core} {
    set_property core_revision 1 $core
    ipx::create_xgui_files $core
    ipx::update_checksums $core
    ipx::check_integrity $core
    ipx::save_core $core
    close_project
}

proc axil_4k {core busif} {
    set mm [ipx::get_memory_maps $busif -of_objects $core]
    foreach ab [ipx::get_address_blocks -of_objects $mm] { set_property range 4096 $ab }
}

# ======================================================================= axis_spi_master
set d $root/ip_repo/axis_spi_master
set core [start_pkg $root $part axis_spi_master axis_spi_master [list $d/hdl/axis_spi_master.v]]
set_property name         axis_spi_master $core
set_property display_name "AXI-Stream SPI Master" $core
set_property description  "One SPI master domain: AXI-Stream bytes in/out, CS framed by TLAST or every N bytes, IOB-registered pins, runtime AXI-Lite overrides of every parameter." $core
set_property version 1.1 $core
set_property vendor_display_name "jdlabs" $core
set_param_ui $core C_SCLK_DIV       "SCLK half-period (aclk cycles)" "f_SCLK = f_aclk / (2*N). 100 MHz aclk: 1=50, 2=25, 4=12.5 MHz" range {1 255}
set_param_ui $core C_CPOL           "CPOL (SCLK idle level)" "0: idle low, 1: idle high" list {0 1}
set_param_ui $core C_CPHA           "CPHA" "0: sample on leading edge, 1: sample on trailing edge" list {0 1}
set_param_ui $core C_LSB_FIRST      "LSB first" "0: MSB first (normal), 1: LSB first" list {0 1}
set_param_ui $core C_CS_ACTIVE_HIGH "CS active high" "0: active-low chip select (normal)" list {0 1}
set_param_ui $core C_CS_SETUP       "CS setup (aclk cycles)" "Extra cycles between CS assertion and the first SCLK half period" range {0 255}
set_param_ui $core C_CS_HOLD        "CS hold (aclk cycles)" "Cycles between the last SCLK edge and CS release (at least MISO delay)" range {0 255}
set_param_ui $core C_CS_IDLE        "CS idle (aclk cycles)" "Minimum CS inactive time between frames" range {0 255}
set_param_ui $core C_FRAME_BYTES    "Bytes per CS frame" "0: one CS frame per TLAST chunk; N: also release CS every N bytes (e.g. 3 for 24-bit DAC words)" range {0 65535}
set_param_ui $core C_MISO_DELAY     "MISO sample delay (aclk cycles)" "Default SCLK_DIV+2 = latest safe point (max slave tCO ~ 2*SCLK_DIV*T - 8 ns)" range {0 15}
set_param_ui $core C_S_AXI_ADDR_WIDTH "AXI-Lite address width" "Register window address bits" list {6}
foreach busif {s_axis m_axis s_axi} {
    if {[llength [ipx::get_bus_interfaces $busif -of_objects $core]] == 0} { error "interface $busif not inferred" }
}
ipx::associate_bus_interfaces -busif s_axis -clock aclk $core
ipx::associate_bus_interfaces -busif m_axis -clock aclk $core
ipx::associate_bus_interfaces -busif s_axi  -clock aclk $core
axil_4k $core s_axi
# lockstep: an unconnected sync_go means "free running"
set_property driver_value 1 [ipx::get_ports sync_go -of_objects $core]
finish_pkg $core
puts "PACKAGED axis_spi_master"

# ======================================================================= axi_stripe_dma
set d $root/ip_repo/axi_stripe_dma
set core [start_pkg $root $part axi_stripe_dma axi_stripe_dma \
    [list $d/hdl/axi_stripe_dma.v $d/hdl/axi_stripe_dma_core.v $d/hdl/sdma_fifo.v]]
set_property name         axi_stripe_dma $core
set_property display_name "AXI Stripe DMA (N-lane)" $core
set_property description  "Striping DMA: one start splits a buffer into N equal chunks and streams them concurrently to N AXI-Stream lanes (and writes N readback streams back). 64-bit AXI4 master, 4KB-safe bursts <= 16 beats." $core
set_property version 1.1 $core
set_property vendor_display_name "jdlabs" $core
set_param_ui $core C_NUM_CH     "Number of lanes" "Number of AXI-Stream TX/RX lane pairs (SPI domains)" range {1 16}
set_param_ui $core C_TX_FIFO_AW "log2 TX FIFO depth (64-bit words)" "9 = 512 x 64 bit = 4 KB per lane (1 BRAM36)" range {5 12}
set_param_ui $core C_RX_FIFO_AW "log2 RX FIFO depth (72-bit words)" "9 = 512 x 72 bit (1 BRAM36)" range {5 12}
set_param_ui $core C_MAX_BURST  "Max AXI burst (beats)" "16 is the AXI3 / HP-port maximum" range {1 16}
set_param_ui $core C_AXI_CACHE  "AxCACHE" "0011 normal non-cacheable bufferable (HP port). 1111 + ACP for coherent access"
set_param_ui $core C_SYNC_DEFAULT "Lockstep at reset" "Reset value of CTRL.SYNC: 1 = all lanes of a transfer load every byte on the same cycle (identical SCLK/CS)" list {0 1}
set_param_ui $core C_S_AXI_ADDR_WIDTH "AXI-Lite address width" "Register window address bits" list {6}
set busifs {s_axi m_axi}
for {set c 0} {$c < 16} {incr c} {
    set m [format m%02d_axis $c]; set s [format s%02d_axis $c]
    lappend busifs $m $s
    if {$c > 0} {
        foreach bi [list $m $s] {
            set_property enablement_dependency "\$C_NUM_CH > $c" [ipx::get_bus_interfaces $bi -of_objects $core]
        }
        foreach pn [list m%02d_axis_tdata m%02d_axis_tvalid m%02d_axis_tready m%02d_axis_tlast \
                         s%02d_axis_tdata s%02d_axis_tvalid s%02d_axis_tready s%02d_axis_tlast] {
            set p [ipx::get_ports [format $pn $c] -of_objects $core]
            set_property enablement_dependency "\$C_NUM_CH > $c" $p
            if {[get_property direction $p] eq "in"} { set_property driver_value 0 $p }
        }
    }
    # lockstep side-band: an unconnected lane is "always ready" and reads as idle on the monitor
    foreach {pn dv} {l%02d_sync_rdy 1 l%02d_mon_sclk 0 l%02d_mon_cs 0} {
        set p [ipx::get_ports [format $pn $c] -of_objects $core]
        set_property driver_value $dv $p
        if {$c > 0} { set_property enablement_dependency "\$C_NUM_CH > $c" $p }
    }
}
foreach bi $busifs {
    if {[llength [ipx::get_bus_interfaces $bi -of_objects $core]] == 0} { error "interface $bi not inferred" }
    ipx::associate_bus_interfaces -busif $bi -clock aclk $core
}
if {[llength [ipx::get_bus_interfaces irq -of_objects $core]] == 0} {
    ipx::infer_bus_interface irq xilinx.com:signal:interrupt_rtl:1.0 $core
}
set_property value LEVEL_HIGH [ipx::add_bus_parameter SENSITIVITY [ipx::get_bus_interfaces irq -of_objects $core]]
axil_4k $core s_axi
finish_pkg $core
puts "PACKAGED axi_stripe_dma"
