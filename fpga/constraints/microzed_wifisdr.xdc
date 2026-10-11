# ==============================================================================
# WiFiSDR Master Constraints for MicroZed Zynq-7000 (XC7Z010 / XC7Z020)
# Target Carrier: MBCC-BK0 (AES-MBCC-BRK-G) Breakout Carrier Card
# PL Bank: Bank 34 (Configured for 3.3V LVCMOS via carrier jumper)
# ==============================================================================

# ------------------------------------------------------------------------------
# Configuration & Voltage Standards
# ------------------------------------------------------------------------------
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]

# ------------------------------------------------------------------------------
# Forwarded Reference Clock Input (20.000 MHz from ESP32-S3 GPIO 41)
# Pin: U18 (Bank 34, IO_L12P_T1_MRCC_34) - Multi-Region Clock Capable P-side
# ------------------------------------------------------------------------------
set_property PACKAGE_PIN U18 [get_ports clk_20m]
set_property IOSTANDARD LVCMOS33 [get_ports clk_20m]

# Primary clock period: 20 MHz = 50.000 ns period
create_clock -period 50.000 -name clk_20m [get_ports clk_20m]
set_input_jitter clk_20m 0.200

# ------------------------------------------------------------------------------
# Lane 0 Data Bus (8 bits driven by ESP32-S3 Core 0 via `wur.gpio_out`)
# ESP32 Pins: GPIO 4, 5, 6, 7, 15, 16, 17, 18
# ------------------------------------------------------------------------------
set_property PACKAGE_PIN T11 [get_ports {lane0_data[0]}]; # ESP GPIO 4  (IO_L1P_T0_34)
set_property PACKAGE_PIN T10 [get_ports {lane0_data[1]}]; # ESP GPIO 5  (IO_L1N_T0_34)
set_property PACKAGE_PIN T12 [get_ports {lane0_data[2]}]; # ESP GPIO 6  (IO_L2P_T0_34)
set_property PACKAGE_PIN U12 [get_ports {lane0_data[3]}]; # ESP GPIO 7  (IO_L2N_T0_34)
set_property PACKAGE_PIN V12 [get_ports {lane0_data[4]}]; # ESP GPIO 15 (IO_L4P_T0_34)
set_property PACKAGE_PIN W13 [get_ports {lane0_data[5]}]; # ESP GPIO 16 (IO_L4N_T0_34)
set_property PACKAGE_PIN T14 [get_ports {lane0_data[6]}]; # ESP GPIO 17 (IO_L5P_T0_34)
set_property PACKAGE_PIN T15 [get_ports {lane0_data[7]}]; # ESP GPIO 18 (IO_L5N_T0_34)

set_property IOSTANDARD LVCMOS33 [get_ports {lane0_data[*]}]

# ------------------------------------------------------------------------------
# Lane 1 Data Bus (8 bits driven by ESP32-S3 Core 1 via `wur.gpio_out`)
# ESP32 Pins: GPIO 3, 46, 9, 10, 11, 12, 13, 14
# ------------------------------------------------------------------------------
set_property PACKAGE_PIN P14 [get_ports {lane1_data[0]}]; # ESP GPIO 3  (IO_L6P_T0_34)
set_property PACKAGE_PIN R14 [get_ports {lane1_data[1]}]; # ESP GPIO 46 (IO_L6N_T0_VREF_34)
set_property PACKAGE_PIN Y16 [get_ports {lane1_data[2]}]; # ESP GPIO 9  (IO_L7P_T1_34)
set_property PACKAGE_PIN Y17 [get_ports {lane1_data[3]}]; # ESP GPIO 10 (IO_L7N_T1_34)
set_property PACKAGE_PIN W14 [get_ports {lane1_data[4]}]; # ESP GPIO 11 (IO_L8P_T1_34)
set_property PACKAGE_PIN Y14 [get_ports {lane1_data[5]}]; # ESP GPIO 12 (IO_L8N_T1_34)
set_property PACKAGE_PIN V15 [get_ports {lane1_data[6]}]; # ESP GPIO 13 (IO_L10P_T1_34)
set_property PACKAGE_PIN W15 [get_ports {lane1_data[7]}]; # ESP GPIO 14 (IO_L10N_T1_34)

set_property IOSTANDARD LVCMOS33 [get_ports {lane1_data[*]}]

# ------------------------------------------------------------------------------
# Hardware Reset & Boot Strapping Outputs to ESP32-S3 (EN & GPIO 0)
# Pins: U13 (EN / esp_rst_n), V13 (GPIO 0 / esp_boot_n) on MBCC-BK0 Header J5
# Active-low: 0 = Asserted, 1 = Released
# ------------------------------------------------------------------------------
set_property PACKAGE_PIN U13 [get_ports esp_rst_n]
set_property IOSTANDARD LVCMOS33 [get_ports esp_rst_n]
set_property DRIVE 8 [get_ports esp_rst_n]
set_property SLEW SLOW [get_ports esp_rst_n]

set_property PACKAGE_PIN V13 [get_ports esp_boot_n]
set_property IOSTANDARD LVCMOS33 [get_ports esp_boot_n]
set_property DRIVE 8 [get_ports esp_boot_n]
set_property SLEW SLOW [get_ports esp_boot_n]

# ------------------------------------------------------------------------------
# Control UART0 EMIO to ESP32-S3 (GPIO 44 RX, GPIO 43 TX)
# Pins: U14 (TX out to ESP RX), U15 (RX in from ESP TX) on MBCC-BK0 Header J5
# ------------------------------------------------------------------------------
set_property PACKAGE_PIN U14 [get_ports uart0_tx]
set_property IOSTANDARD LVCMOS33 [get_ports uart0_tx]
set_property DRIVE 8 [get_ports uart0_tx]
set_property SLEW SLOW [get_ports uart0_tx]

set_property PACKAGE_PIN U15 [get_ports uart0_rx]
set_property IOSTANDARD LVCMOS33 [get_ports uart0_rx]

# ------------------------------------------------------------------------------
# Input Synchronization & Asynchronous Clock Groups
# - GPIO data lines are synchronized via 2-stage synchronizers (ASYNC_REG).
# - The PS clock (clk_fpga_0 @ 100 MHz) and PL MMCM clocks (clk_20m / 240M / 120M)
#   are asynchronous clock domains bridged via SmartConnect and Gray-coded CDC FIFOs.
# ------------------------------------------------------------------------------
set_false_path -from [get_ports {lane0_data[*] lane1_data[*]}]

set_clock_groups -asynchronous \
    -group [get_clocks -include_generated_clocks clk_fpga_0] \
    -group [get_clocks -include_generated_clocks clk_20m]
