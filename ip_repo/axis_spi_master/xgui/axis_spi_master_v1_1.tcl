# Definitional proc to organize widgets for parameters.
proc init_gui { IPINST } {
  ipgui::add_param $IPINST -name "Component_Name"
  #Adding Page
  set Page_0 [ipgui::add_page $IPINST -name "Page 0"]
  ipgui::add_param $IPINST -name "C_CPHA" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_CPOL" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_CS_ACTIVE_HIGH" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_CS_HOLD" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_CS_IDLE" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_CS_SETUP" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_FRAME_BYTES" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_LSB_FIRST" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_MISO_DELAY" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_SCLK_DIV" -parent ${Page_0}
  ipgui::add_param $IPINST -name "C_S_AXI_ADDR_WIDTH" -parent ${Page_0}


}

proc update_PARAM_VALUE.C_CPHA { PARAM_VALUE.C_CPHA } {
	# Procedure called to update C_CPHA when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_CPHA { PARAM_VALUE.C_CPHA } {
	# Procedure called to validate C_CPHA
	return true
}

proc update_PARAM_VALUE.C_CPOL { PARAM_VALUE.C_CPOL } {
	# Procedure called to update C_CPOL when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_CPOL { PARAM_VALUE.C_CPOL } {
	# Procedure called to validate C_CPOL
	return true
}

proc update_PARAM_VALUE.C_CS_ACTIVE_HIGH { PARAM_VALUE.C_CS_ACTIVE_HIGH } {
	# Procedure called to update C_CS_ACTIVE_HIGH when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_CS_ACTIVE_HIGH { PARAM_VALUE.C_CS_ACTIVE_HIGH } {
	# Procedure called to validate C_CS_ACTIVE_HIGH
	return true
}

proc update_PARAM_VALUE.C_CS_HOLD { PARAM_VALUE.C_CS_HOLD } {
	# Procedure called to update C_CS_HOLD when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_CS_HOLD { PARAM_VALUE.C_CS_HOLD } {
	# Procedure called to validate C_CS_HOLD
	return true
}

proc update_PARAM_VALUE.C_CS_IDLE { PARAM_VALUE.C_CS_IDLE } {
	# Procedure called to update C_CS_IDLE when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_CS_IDLE { PARAM_VALUE.C_CS_IDLE } {
	# Procedure called to validate C_CS_IDLE
	return true
}

proc update_PARAM_VALUE.C_CS_SETUP { PARAM_VALUE.C_CS_SETUP } {
	# Procedure called to update C_CS_SETUP when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_CS_SETUP { PARAM_VALUE.C_CS_SETUP } {
	# Procedure called to validate C_CS_SETUP
	return true
}

proc update_PARAM_VALUE.C_FRAME_BYTES { PARAM_VALUE.C_FRAME_BYTES } {
	# Procedure called to update C_FRAME_BYTES when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_FRAME_BYTES { PARAM_VALUE.C_FRAME_BYTES } {
	# Procedure called to validate C_FRAME_BYTES
	return true
}

proc update_PARAM_VALUE.C_LSB_FIRST { PARAM_VALUE.C_LSB_FIRST } {
	# Procedure called to update C_LSB_FIRST when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_LSB_FIRST { PARAM_VALUE.C_LSB_FIRST } {
	# Procedure called to validate C_LSB_FIRST
	return true
}

proc update_PARAM_VALUE.C_MISO_DELAY { PARAM_VALUE.C_MISO_DELAY } {
	# Procedure called to update C_MISO_DELAY when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_MISO_DELAY { PARAM_VALUE.C_MISO_DELAY } {
	# Procedure called to validate C_MISO_DELAY
	return true
}

proc update_PARAM_VALUE.C_SCLK_DIV { PARAM_VALUE.C_SCLK_DIV } {
	# Procedure called to update C_SCLK_DIV when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_SCLK_DIV { PARAM_VALUE.C_SCLK_DIV } {
	# Procedure called to validate C_SCLK_DIV
	return true
}

proc update_PARAM_VALUE.C_S_AXI_ADDR_WIDTH { PARAM_VALUE.C_S_AXI_ADDR_WIDTH } {
	# Procedure called to update C_S_AXI_ADDR_WIDTH when any of the dependent parameters in the arguments change
}

proc validate_PARAM_VALUE.C_S_AXI_ADDR_WIDTH { PARAM_VALUE.C_S_AXI_ADDR_WIDTH } {
	# Procedure called to validate C_S_AXI_ADDR_WIDTH
	return true
}


proc update_MODELPARAM_VALUE.C_SCLK_DIV { MODELPARAM_VALUE.C_SCLK_DIV PARAM_VALUE.C_SCLK_DIV } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_SCLK_DIV}] ${MODELPARAM_VALUE.C_SCLK_DIV}
}

proc update_MODELPARAM_VALUE.C_CPOL { MODELPARAM_VALUE.C_CPOL PARAM_VALUE.C_CPOL } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_CPOL}] ${MODELPARAM_VALUE.C_CPOL}
}

proc update_MODELPARAM_VALUE.C_CPHA { MODELPARAM_VALUE.C_CPHA PARAM_VALUE.C_CPHA } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_CPHA}] ${MODELPARAM_VALUE.C_CPHA}
}

proc update_MODELPARAM_VALUE.C_LSB_FIRST { MODELPARAM_VALUE.C_LSB_FIRST PARAM_VALUE.C_LSB_FIRST } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_LSB_FIRST}] ${MODELPARAM_VALUE.C_LSB_FIRST}
}

proc update_MODELPARAM_VALUE.C_CS_ACTIVE_HIGH { MODELPARAM_VALUE.C_CS_ACTIVE_HIGH PARAM_VALUE.C_CS_ACTIVE_HIGH } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_CS_ACTIVE_HIGH}] ${MODELPARAM_VALUE.C_CS_ACTIVE_HIGH}
}

proc update_MODELPARAM_VALUE.C_CS_SETUP { MODELPARAM_VALUE.C_CS_SETUP PARAM_VALUE.C_CS_SETUP } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_CS_SETUP}] ${MODELPARAM_VALUE.C_CS_SETUP}
}

proc update_MODELPARAM_VALUE.C_CS_HOLD { MODELPARAM_VALUE.C_CS_HOLD PARAM_VALUE.C_CS_HOLD } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_CS_HOLD}] ${MODELPARAM_VALUE.C_CS_HOLD}
}

proc update_MODELPARAM_VALUE.C_CS_IDLE { MODELPARAM_VALUE.C_CS_IDLE PARAM_VALUE.C_CS_IDLE } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_CS_IDLE}] ${MODELPARAM_VALUE.C_CS_IDLE}
}

proc update_MODELPARAM_VALUE.C_FRAME_BYTES { MODELPARAM_VALUE.C_FRAME_BYTES PARAM_VALUE.C_FRAME_BYTES } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_FRAME_BYTES}] ${MODELPARAM_VALUE.C_FRAME_BYTES}
}

proc update_MODELPARAM_VALUE.C_MISO_DELAY { MODELPARAM_VALUE.C_MISO_DELAY PARAM_VALUE.C_MISO_DELAY } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_MISO_DELAY}] ${MODELPARAM_VALUE.C_MISO_DELAY}
}

proc update_MODELPARAM_VALUE.C_S_AXI_ADDR_WIDTH { MODELPARAM_VALUE.C_S_AXI_ADDR_WIDTH PARAM_VALUE.C_S_AXI_ADDR_WIDTH } {
	# Procedure called to set VHDL generic/Verilog parameter value(s) based on TCL parameter value
	set_property value [get_property value ${PARAM_VALUE.C_S_AXI_ADDR_WIDTH}] ${MODELPARAM_VALUE.C_S_AXI_ADDR_WIDTH}
}

