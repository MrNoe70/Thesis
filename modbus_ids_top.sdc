# ==============================================================================
# modbus_ids_top.sdc — Timing Constraints for Modbus/TCP IDS on DE1-SoC
# Quartus Prime Lite 18.1 / Cyclone V 5CSEMA5F31C6
#
# Clocks:
#   CLOCK_50       — 50 MHz board oscillator (PIN_AF14)
#   h2f_user0_clk  — HPS h2f_user0_clk (~97.37 MHz), auto-derived by Quartus
#                    from the HPS PLL. Full path:
#                    u_soc_system|hps_0|fpga_interfaces|clocks_resets|h2f_user0_clk
#   HPS DDR3 clock — handled internally by soc_system.qip (do not constrain)
# ==============================================================================

# ==============================================================================
# 1. Primary board clock — CLOCK_50 (50 MHz = 20 ns period)
# ==============================================================================
create_clock -name {CLOCK_50} \
             -period 20.000 \
             -waveform {0.000 10.000} \
             [get_ports {CLOCK_50}]

# ==============================================================================
# 2. HPS h2f_user0_clk — Quartus auto-derives this clock from the HPS PLL.
#    Actual achieved: ~97.37 MHz (10.27 ns period).
#    DO NOT use create_generated_clock here — the source pin is inside the HPS
#    hard block and is not accessible as an FPGA fabric pin.
#    Quartus derives it automatically and names it:
#    u_soc_system|hps_0|fpga_interfaces|clocks_resets|h2f_user0_clk
# ==============================================================================

# ==============================================================================
# 3. Cut timing paths between unrelated clock domains
#    CLOCK_50 and h2f_user0_clk are asynchronous — no synchronization needed
#    for the detection pipeline outputs (LEDR, HEX are false paths anyway).
# ==============================================================================
set_clock_groups -asynchronous \
    -group [get_clocks {CLOCK_50}] \
    -group [get_clocks {u_soc_system|hps_0|fpga_interfaces|clocks_resets|h2f_user0_clk}]

# Cut CLOCK_50 from all HPS internal clocks (DDR3, EMAC, etc.)
set_clock_groups -asynchronous \
    -group [get_clocks {CLOCK_50}] \
    -group [get_clocks {soc_system*}]

# ==============================================================================
# 4. Input delay constraints for FPGA-side inputs
#    SW[0] is a slow pushbutton — generous slack allowed
# ==============================================================================
set_input_delay -clock {CLOCK_50} -max 3.0 [get_ports {SW[0]}]
set_input_delay -clock {CLOCK_50} -min 0.5 [get_ports {SW[0]}]

# ==============================================================================
# 5. False paths for LED and HEX display outputs
#    These are asynchronous display peripherals with no external clock edge
#    requirements. set_output_delay is inappropriate; set_false_path is correct.
# ==============================================================================
set_false_path -to [get_ports {LEDR[*]}]
set_false_path -to [get_ports {HEX0[*]}]
set_false_path -to [get_ports {HEX1[*]}]
set_false_path -to [get_ports {HEX2[*]}]
set_false_path -to [get_ports {HEX3[*]}]
set_false_path -to [get_ports {HEX4[*]}]
set_false_path -to [get_ports {HEX5[*]}]

# ==============================================================================
# 6. False paths for HPS IO pins
#    These are controlled entirely by HPS hardware — not by FPGA timing
# ==============================================================================
set_false_path -to   [get_ports {HPS_UART_TX}]
set_false_path -from [get_ports {HPS_UART_RX}]
set_false_path -from [get_ports {HPS_UART_CTS}]
set_false_path -to   [get_ports {HPS_UART_RTS}]

set_false_path -to   [get_ports {HPS_SD_CLK}]
set_false_path -from [get_ports {HPS_SD_CMD}]
set_false_path -from [get_ports {HPS_SD_DATA0}]
set_false_path -from [get_ports {HPS_SD_DATA1}]
set_false_path -from [get_ports {HPS_SD_DATA2}]
set_false_path -from [get_ports {HPS_SD_DATA3}]

# HPS_ENET_INT_N removed — PIN_C19 is an HPS GPIO pad, not FPGA fabric I/O
set_false_path -from [get_ports {HPS_ENET_RX_CLK}]
set_false_path -from [get_ports {HPS_ENET_RX_DATA0}]
set_false_path -from [get_ports {HPS_ENET_RX_DATA1}]
set_false_path -from [get_ports {HPS_ENET_RX_DATA2}]
set_false_path -from [get_ports {HPS_ENET_RX_DATA3}]
set_false_path -from [get_ports {HPS_ENET_RX_DV}]
set_false_path -to   [get_ports {HPS_ENET_GTX_CLK}]
set_false_path -to   [get_ports {HPS_ENET_MDC}]
set_false_path -to   [get_ports {HPS_ENET_TX_DATA0}]
set_false_path -to   [get_ports {HPS_ENET_TX_DATA1}]
set_false_path -to   [get_ports {HPS_ENET_TX_DATA2}]
set_false_path -to   [get_ports {HPS_ENET_TX_DATA3}]
set_false_path -to   [get_ports {HPS_ENET_TX_EN}]

# ==============================================================================
# 7. Derive clock uncertainty (accounts for PLL jitter, clock skew)
# ==============================================================================
derive_clock_uncertainty
