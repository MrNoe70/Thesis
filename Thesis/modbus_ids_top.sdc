# ==============================================================================
# modbus_ids_top.sdc — Timing Constraints for DE1-SoC
# ==============================================================================

# Main 50 MHz clock
create_clock -name {CLOCK_50} -period 20.000 [get_ports {CLOCK_50}]

# HPS ENET RX clock (125 MHz)
create_clock -name {HPS_ENET_RX_CLK} -period 8.000 [get_ports {HPS_ENET_RX_CLK}]

# Derive PLL clocks automatically
derive_pll_clocks

# Derive clock uncertainty
derive_clock_uncertainty

# Cut timing paths from HPS reset to FPGA logic (false path)
set_false_path -from [get_ports {HPS_DDR3_*}]
set_false_path -from [get_ports {HPS_ENET_*}]

# Output delay constraints for LEDs and HEX displays (relaxed)
set_output_delay -clock {CLOCK_50} -max 3.0 [get_ports {LEDR[*]}]
set_output_delay -clock {CLOCK_50} -min 0.0 [get_ports {LEDR[*]}]
set_output_delay -clock {CLOCK_50} -max 3.0 [get_ports {HEX0[*]}]
set_output_delay -clock {CLOCK_50} -min 0.0 [get_ports {HEX0[*]}]
set_output_delay -clock {CLOCK_50} -max 3.0 [get_ports {HEX1[*]}]
set_output_delay -clock {CLOCK_50} -min 0.0 [get_ports {HEX1[*]}]
set_output_delay -clock {CLOCK_50} -max 3.0 [get_ports {HEX2[*]}]
set_output_delay -clock {CLOCK_50} -min 0.0 [get_ports {HEX2[*]}]
set_output_delay -clock {CLOCK_50} -max 3.0 [get_ports {HEX3[*]}]
set_output_delay -clock {CLOCK_50} -min 0.0 [get_ports {HEX3[*]}]
set_output_delay -clock {CLOCK_50} -max 3.0 [get_ports {HEX4[*]}]
set_output_delay -clock {CLOCK_50} -min 0.0 [get_ports {HEX4[*]}]
set_output_delay -clock {CLOCK_50} -max 3.0 [get_ports {HEX5[*]}]
set_output_delay -clock {CLOCK_50} -min 0.0 [get_ports {HEX5[*]}]

# Input delay for SW
set_input_delay -clock {CLOCK_50} -max 3.0 [get_ports {SW[0]}]
set_input_delay -clock {CLOCK_50} -min 0.0 [get_ports {SW[0]}]
