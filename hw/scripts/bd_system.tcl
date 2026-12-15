# Block design "system" for the Kria KR260 (K26 SOM) base build.
#
#   ps (zynq_ultra_ps_e, KR260 board preset trimmed to: DDR4, QSPI, UART1, I2C1, GEM1/RGMII)
#     pl_clk0 100 MHz ---- every PL block (one clock domain)
#     M_AXI_HPM0_FPD -> axi_periph -> stripe_dma/s_axi, spi0..N-1/s_axi, gpio_* (control path)
#     S_AXI_HP0_FPD  <- axi_hp     <- stripe_dma/m_axi                      (data path, 64 bit)
#     pl_ps_irq0     <- stripe_dma irq
#   stripe_dma mXX_axis -> spiXX s_axis   (TX bytes)
#   spiXX m_axis        -> stripe_dma sXX_axis (RX bytes / completion)
#   lockstep: spiXX sync_rdy/mon_* -> stripe_dma lXX_*, stripe_dma sync_go -> every spiXX
#
# create_system_bd NSPI SPI_DEFAULTS HDR_GPIO_WIDTH GPIO_PMODS
#   NSPI           number of SPI domains (= stripe_dma C_NUM_CH)
#   SPI_DEFAULTS   dict of axis_spi_master parameters applied to every SPI instance
#   HDR_GPIO_WIDTH number of spare Raspberry Pi header pins on the header AXI GPIO (0 = none)
#   GPIO_PMODS     Pmod connectors that get an 8-bit AXI GPIO each (e.g. {1 2 3 4})

# Fixed register map (also in sw/app/src/platform_map.h). M_AXI_HPM0_FPD = 0xA000_0000.
set ::ADDR_DMA        0xA0000000
set ::ADDR_SPI0       0xA0010000   ;# + i * 0x1000
set ::ADDR_GPIO_BOARD 0xA0020000
set ::ADDR_GPIO_HDR   0xA0030000
set ::ADDR_GPIO_PMOD0 0xA0040000   ;# + (n-1) * 0x10000 for Pmod n (fixed per connector)

proc create_system_bd {nspi spi_defaults hdr_gpio_width gpio_pmods} {
    create_bd_design system

    # ------------------------------------------------------------------ PS
    set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:zynq_ultra_ps_e ps]
    apply_bd_automation -rule xilinx.com:bd_rule:zynq_ultra_ps_e -config {apply_board_preset "1"} $ps
    # Only what the firmware uses stays enabled. In particular nothing uses the PS-GTR
    # transceivers (GEM0/SGMII, DisplayPort, USB3), so psu_init has no SERDES / reference
    # clock dependencies; Ethernet is GEM1 (RGMII on MIO, RJ45 J10C "PS ETH1").
    set_property -dict [list \
        CONFIG.PSU__ENET0__PERIPHERAL__ENABLE {0} \
        CONFIG.PSU__DISPLAYPORT__PERIPHERAL__ENABLE {0} \
        CONFIG.PSU__DPAUX__PERIPHERAL__ENABLE {0} \
        CONFIG.PSU__USB0__PERIPHERAL__ENABLE {0} \
        CONFIG.PSU__USB1__PERIPHERAL__ENABLE {0} \
        CONFIG.PSU__USB3_0__PERIPHERAL__ENABLE {0} \
        CONFIG.PSU__USB3_1__PERIPHERAL__ENABLE {0} \
        CONFIG.PSU__USB0__RESET__ENABLE {0} \
        CONFIG.PSU__USB1__RESET__ENABLE {0} \
        CONFIG.PSU__FPGA_PL0_ENABLE {1} \
        CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ {100} \
        CONFIG.PSU__FPGA_PL1_ENABLE {0} \
        CONFIG.PSU__USE__M_AXI_GP0 {1} \
        CONFIG.PSU__MAXIGP0__DATA_WIDTH {32} \
        CONFIG.PSU__USE__M_AXI_GP1 {0} \
        CONFIG.PSU__USE__M_AXI_GP2 {0} \
        CONFIG.PSU__USE__S_AXI_GP2 {1} \
        CONFIG.PSU__SAXIGP2__DATA_WIDTH {64} \
        CONFIG.PSU__USE__IRQ0 {1} \
    ] $ps

    set clk  [get_bd_pins ps/pl_clk0]
    set rst  [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_100]
    connect_bd_net [get_bd_pins ps/pl_resetn0] [get_bd_pins rst_100/ext_reset_in]
    connect_bd_net $clk [get_bd_pins rst_100/slowest_sync_clk]
    set prstn [get_bd_pins rst_100/peripheral_aresetn]
    set irstn [get_bd_pins rst_100/interconnect_aresetn]
    connect_bd_net $clk [get_bd_pins ps/maxihpm0_fpd_aclk] [get_bd_pins ps/saxihp0_fpd_aclk]

    # ------------------------------------------------------------------ IP
    set have_hdr [expr {$hdr_gpio_width > 0}]
    set nmi [expr {1 + $nspi + 1 + $have_hdr + [llength $gpio_pmods]}]
    set periph [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_periph]
    # S00 register slice: breaks the long PS -> fabric route of the HPM0 channels (timing margin)
    set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI $nmi CONFIG.STRATEGY {1} CONFIG.S00_HAS_REGSLICE {1}] $periph
    set hp [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_hp]
    set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {1}] $hp

    set dma [create_bd_cell -type ip -vlnv jdlabs.local:ip:axi_stripe_dma:1.1 stripe_dma]
    set_property CONFIG.C_NUM_CH $nspi $dma

    for {set i 0} {$i < $nspi} {incr i} {
        set s [create_bd_cell -type ip -vlnv jdlabs.local:ip:axis_spi_master:1.1 spi$i]
        set cfg {}
        dict for {k v} $spi_defaults { lappend cfg CONFIG.$k $v }
        if {[llength $cfg]} { set_property -dict $cfg $s }
        connect_bd_intf_net [get_bd_intf_pins stripe_dma/[format m%02d_axis $i]] [get_bd_intf_pins spi$i/s_axis]
        connect_bd_intf_net [get_bd_intf_pins spi$i/m_axis] [get_bd_intf_pins stripe_dma/[format s%02d_axis $i]]
        # lockstep group + alignment monitor
        connect_bd_net [get_bd_pins spi$i/sync_rdy] [get_bd_pins stripe_dma/[format l%02d_sync_rdy $i]]
        connect_bd_net [get_bd_pins spi$i/mon_sclk] [get_bd_pins stripe_dma/[format l%02d_mon_sclk $i]]
        connect_bd_net [get_bd_pins spi$i/mon_cs]   [get_bd_pins stripe_dma/[format l%02d_mon_cs $i]]
        connect_bd_net [get_bd_pins stripe_dma/sync_go] [get_bd_pins spi$i/sync_go]
        foreach sig {sclk mosi cs} {
            create_bd_port -dir O spi${i}_$sig
            connect_bd_net [get_bd_pins spi$i/spi_$sig] [get_bd_ports spi${i}_$sig]
        }
        create_bd_port -dir I spi${i}_miso
        connect_bd_net [get_bd_ports spi${i}_miso] [get_bd_pins spi$i/spi_miso]
    }

    # board outputs: [1:0] user LEDs 0 and 1 (F8, E8), [2] fan_en_b (0 = fan on, the reset value)
    set gb [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 gpio_board]
    set_property -dict [list CONFIG.C_GPIO_WIDTH {3} CONFIG.C_ALL_OUTPUTS {1} CONFIG.C_DOUT_DEFAULT {0x00000000}] $gb
    create_bd_intf_port -mode Master -vlnv xilinx.com:interface:gpio_rtl:1.0 board_out
    connect_bd_intf_net [get_bd_intf_pins gpio_board/GPIO] [get_bd_intf_ports board_out]

    # spare Raspberry Pi header pins: one bidirectional GPIO (direction per pin via TRI, inputs at reset)
    if {$have_hdr} {
        set g [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 gpio_hdr]
        set_property -dict [list CONFIG.C_GPIO_WIDTH $hdr_gpio_width CONFIG.C_ALL_INPUTS {0} CONFIG.C_ALL_OUTPUTS {0} \
            CONFIG.C_TRI_DEFAULT {0xFFFFFFFF}] $g
        create_bd_intf_port -mode Master -vlnv xilinx.com:interface:gpio_rtl:1.0 hdr
        connect_bd_intf_net [get_bd_intf_pins gpio_hdr/GPIO] [get_bd_intf_ports hdr]
    }
    # one 8-bit bidirectional GPIO per Pmod
    foreach pm $gpio_pmods {
        set n gpio_pmod$pm
        set g [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio:2.0 $n]
        set_property -dict [list CONFIG.C_GPIO_WIDTH {8} CONFIG.C_ALL_INPUTS {0} CONFIG.C_ALL_OUTPUTS {0} \
            CONFIG.C_TRI_DEFAULT {0xFFFFFFFF}] $g
        create_bd_intf_port -mode Master -vlnv xilinx.com:interface:gpio_rtl:1.0 pmod$pm
        connect_bd_intf_net [get_bd_intf_pins $n/GPIO] [get_bd_intf_ports pmod$pm]
    }

    # interrupt: pl_ps_irq0[0] = stripe_dma (GIC ID 121)
    connect_bd_net [get_bd_pins stripe_dma/irq] [get_bd_pins ps/pl_ps_irq0]

    # ------------------------------------------------------------------ AXI
    connect_bd_intf_net [get_bd_intf_pins ps/M_AXI_HPM0_FPD] [get_bd_intf_pins axi_periph/S00_AXI]
    set slaves [list stripe_dma/s_axi]
    for {set i 0} {$i < $nspi} {incr i} { lappend slaves spi$i/s_axi }
    lappend slaves gpio_board/S_AXI
    if {$have_hdr} { lappend slaves gpio_hdr/S_AXI }
    foreach pm $gpio_pmods { lappend slaves gpio_pmod$pm/S_AXI }
    set k 0
    foreach sl $slaves {
        connect_bd_intf_net [get_bd_intf_pins axi_periph/[format M%02d_AXI $k]] [get_bd_intf_pins $sl]
        incr k
    }
    connect_bd_intf_net [get_bd_intf_pins stripe_dma/m_axi] [get_bd_intf_pins axi_hp/S00_AXI]
    connect_bd_intf_net [get_bd_intf_pins axi_hp/M00_AXI] [get_bd_intf_pins ps/S_AXI_HP0_FPD]

    # ------------------------------------------------------------------ clocks / resets
    foreach cell [list axi_periph axi_hp] {
        foreach p [get_bd_pins $cell/* -filter {TYPE == clk}] { connect_bd_net $clk $p }
        foreach p [get_bd_pins $cell/* -filter {TYPE == rst}] {
            if {[get_property NAME $p] eq "ARESETN"} { connect_bd_net $irstn $p } else { connect_bd_net $prstn $p }
        }
    }
    set cells [list stripe_dma gpio_board]
    for {set i 0} {$i < $nspi} {incr i} { lappend cells spi$i }
    if {$have_hdr} { lappend cells gpio_hdr }
    foreach pm $gpio_pmods { lappend cells gpio_pmod$pm }
    foreach cell $cells {
        foreach p [get_bd_pins $cell/* -filter {TYPE == clk}] { connect_bd_net $clk $p }
        foreach p [get_bd_pins $cell/* -filter {TYPE == rst}] { connect_bd_net $prstn $p }
    }

    # ------------------------------------------------------------------ addresses
    # control path: fixed map (explicit, so the software map never depends on auto-assignment)
    set sp [get_bd_addr_spaces ps/Data]
    proc ::map_slave {sp cell offset range} {
        set seg [get_bd_addr_segs -of_objects [get_bd_intf_pins -of_objects [get_bd_cells $cell] -filter {MODE == Slave && VLNV =~ "*aximm*"}]]
        if {[llength $seg] != 1} { error "address segment of $cell not found ($seg)" }
        assign_bd_address -offset $offset -range $range -target_address_space $sp $seg -force
    }
    map_slave $sp stripe_dma $::ADDR_DMA 4K
    for {set i 0} {$i < $nspi} {incr i} {
        map_slave $sp spi$i [format 0x%08X [expr {$::ADDR_SPI0 + $i * 0x1000}]] 4K
    }
    map_slave $sp gpio_board $::ADDR_GPIO_BOARD 64K
    if {$have_hdr} { map_slave $sp gpio_hdr $::ADDR_GPIO_HDR 64K }
    foreach pm $gpio_pmods {
        map_slave $sp gpio_pmod$pm [format 0x%08X [expr {$::ADDR_GPIO_PMOD0 + ($pm - 1) * 0x10000}]] 64K
    }
    # data path: the DMA has 32-bit addresses and sees the low 2 GB of DDR (where the firmware lives)
    assign_bd_address
    foreach seg [get_bd_addr_segs -quiet stripe_dma/m_axi/SEG_ps_*] {
        if {![string match "*DDR_LOW" [get_property NAME $seg]]} { exclude_bd_addr_seg $seg }
    }
    if {[llength [get_bd_addr_segs -quiet stripe_dma/m_axi/SEG_ps_*DDR_LOW]] != 1} { error "DMA cannot reach DDR_LOW" }
    regenerate_bd_layout
    validate_bd_design
    save_bd_design
}
