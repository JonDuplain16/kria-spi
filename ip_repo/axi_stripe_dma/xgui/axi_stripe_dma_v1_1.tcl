# Definitional proc to organize widgets for parameters.
proc init_gui { IPINST } {
  ipgui::add_param $IPINST -name "Component_Name"
  #Adding Page
  set Page_0 [ipgui::add_page $IPINST -name "Page 0"]
  ipgui::add_param $IPINST -name "C_AXI_CACHE" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_MAX_BURST" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_NUM_CH" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_RX_FIFO_AW" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_SYNC_DEFAULT" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_S_AXI_ADDR_WIDTH" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_TX_FIFO_AW" -parent ${Page_0}


}

proc update_PARAM_VALUE.C_AXI_CACHE { PARAM_VALUE.C_AXI_CACHE } {
	# Procedure called to update C_AXI_CACHE when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_AXI_CACHE { PARAM_VALUE.C_AXI_CACHE } {
	# Procedure called to validate C_AXI_CACHE
	return true
}

proc update_PARAM_VALUE.C_MAX_BURST { PARAM_VALUE.C_MAX_BURST } {
	# Procedure called to update C_MAX_BURST when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_MAX_BURST { PARAM_VALUE.C_MAX_BURST } {
	# Procedure called to validate C_MAX_BURST
	return true
}

proc update_PARAM_VALUE.C_NUM_CH { PARAM_VALUE.C_NUM_CH } {
	# Procedure called to update C_NUM_CH when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_NUM_CH { PARAM_VALUE.C_NUM_CH } {
	# Procedure called to validate C_NUM_CH
	return true
}

proc update_PARAM_VALUE.C_RX_FIFO_AW { PARAM_VALUE.C_RX_FIFO_AW } {
	# Procedure called to update C_RX_FIFO_AW when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_RX_FIFO_AW { PARAM_VALUE.C_RX_FIFO_AW } {
	# Procedure called to validate C_RX_FIFO_AW
	return true
}

proc update_PARAM_VALUE.C_SYNC_DEFAULT { PARAM_VALUE.C_SYNC_DEFAULT } {
	# Procedure called to update C_SYNC_DEFAULT when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_SYNC_DEFAULT { PARAM_VALUE.C_SYNC_DEFAULT } {
	# Procedure called to validate C_SYNC_DEFAULT
	return true
}

proc update_PARAM_VALUE.C_S_AXI_ADDR_WIDTH { PARAM_VALUE.C_S_AXI_ADDR_WIDTH } {
	# Procedure called to update C_S_AXI_ADDR_WIDTH when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_S_AXI_ADDR_WIDTH { PARAM_VALUE.C_S_AXI_ADDR_WIDTH } {
	# Procedure called to validate C_S_AXI_ADDR_WIDTH
	return true
}

proc update_PARAM_VALUE.C_TX_FIFO_AW { PARAM_VALUE.C_TX_FIFO_AW } {
	# Procedure called to update C_TX_FIFO_AW when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_TX_FIFO_AW { PARAM_VALUE.C_TX_FIFO_AW } {
	# Procedure called to validate C_TX_FIFO_AW
	return true
}


proc update_MODELPARAM_VALUE.C_NUM_CH { MODELPARAM_VALUE.C_NUM_CH PARAM_VALUE.C_NUM_CH } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_NUM_CH}] ${MODELPARAM_VALUE.C_NUM_CH}
}

proc update_MODELPARAM_VALUE.C_TX_FIFO_AW { MODELPARAM_VALUE.C_TX_FIFO_AW PARAM_VALUE.C_TX_FIFO_AW } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_TX_FIFO_AW}] ${MODELPARAM_VALUE.C_TX_FIFO_AW}
}

proc update_MODELPARAM_VALUE.C_RX_FIFO_AW { MODELPARAM_VALUE.C_RX_FIFO_AW PARAM_VALUE.C_RX_FIFO_AW } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_RX_FIFO_AW}] ${MODELPARAM_VALUE.C_RX_FIFO_AW}
}

proc update_MODELPARAM_VALUE.C_MAX_BURST { MODELPARAM_VALUE.C_MAX_BURST PARAM_VALUE.C_MAX_BURST } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_MAX_BURST}] ${MODELPARAM_VALUE.C_MAX_BURST}
}

proc update_MODELPARAM_VALUE.C_AXI_CACHE { MODELPARAM_VALUE.C_AXI_CACHE PARAM_VALUE.C_AXI_CACHE } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_AXI_CACHE}] ${MODELPARAM_VALUE.C_AXI_CACHE}
}

proc update_MODELPARAM_VALUE.C_SYNC_DEFAULT { MODELPARAM_VALUE.C_SYNC_DEFAULT PARAM_VALUE.C_SYNC_DEFAULT } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_SYNC_DEFAULT}] ${MODELPARAM_VALUE.C_SYNC_DEFAULT}
}

proc update_MODELPARAM_VALUE.C_S_AXI_ADDR_WIDTH { MODELPARAM_VALUE.C_S_AXI_ADDR_WIDTH PARAM_VALUE.C_S_AXI_ADDR_WIDTH } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_S_AXI_ADDR_WIDTH}] ${MODELPARAM_VALUE.C_S_AXI_ADDR_WIDTH}
}

