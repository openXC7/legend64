# See LICENSE for license details.
# hdmi_test_top: the board's 200 MHz clock, the reset button, two push-buttons (centre, west) and the LEDs. The HDMI and I2C pins
# are the system's (../constraint/hdmi.xdc, read as well). Read with read_xdc -unmanaged.
set_property CFGBVS GND [current_design]
set_property CONFIG_VOLTAGE 1.8 [current_design]
# (on this board the DCI match is never reported: do not wait for it, or the FPGA stays unconfigured)
set_property BITSTREAM.STARTUP.MATCH_CYCLE NoWait [current_design]
set_property -dict {PACKAGE_PIN E19 IOSTANDARD DIFF_SSTL15} [get_ports sys_clk_p]
set_property -dict {PACKAGE_PIN E18 IOSTANDARD DIFF_SSTL15} [get_ports sys_clk_n]
create_clock -period 5.000 -name sys_clk_p [get_ports sys_clk_p]
set_property -dict {PACKAGE_PIN AV40 IOSTANDARD LVCMOS18} [get_ports sys_rst]
set_property -dict {PACKAGE_PIN AV39 IOSTANDARD LVCMOS18} [get_ports {GPIO_SW[0]}]
set_property -dict {PACKAGE_PIN AW40 IOSTANDARD LVCMOS18} [get_ports {GPIO_SW[1]}]
set_property -dict {PACKAGE_PIN AM39 IOSTANDARD LVCMOS18} [get_ports {LED[0]}]
set_property -dict {PACKAGE_PIN AN39 IOSTANDARD LVCMOS18} [get_ports {LED[1]}]
set_property -dict {PACKAGE_PIN AR37 IOSTANDARD LVCMOS18} [get_ports {LED[2]}]
set_property -dict {PACKAGE_PIN AT37 IOSTANDARD LVCMOS18} [get_ports {LED[3]}]
set_property -dict {PACKAGE_PIN AR35 IOSTANDARD LVCMOS18} [get_ports {LED[4]}]
set_property -dict {PACKAGE_PIN AP41 IOSTANDARD LVCMOS18} [get_ports {LED[5]}]
set_property -dict {PACKAGE_PIN AP42 IOSTANDARD LVCMOS18} [get_ports {LED[6]}]
set_property -dict {PACKAGE_PIN AU39 IOSTANDARD LVCMOS18} [get_ports {LED[7]}]
set_false_path -to [get_ports {LED[*]}]
set_false_path -from [get_ports {sys_rst GPIO_SW[*]}]
