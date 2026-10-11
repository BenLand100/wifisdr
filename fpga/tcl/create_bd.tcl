# ==============================================================================
# WiFiSDR Block Design Creation Script
# Target: Xilinx Zynq-7000 MicroZed (XC7Z010 / XC7Z020)
# ==============================================================================

# Ensure settings are loaded
set script_dir [file dirname [file normalize [info script]]]
source [file join $script_dir "settings.tcl"]

# Open or create project
if {[get_projects -quiet $proj_name] eq ""} {
    file mkdir $build_dir
    create_project -force $proj_name $build_dir -part $target_part
}

# Add all HDL sources
add_files -norecurse [glob [file join $hdl_dir "*.v"]]
if {[llength [glob -nocomplain [file join $hdl_dir "*.vh"]]] > 0} {
    add_files -norecurse [glob [file join $hdl_dir "*.vh"]]
}
set_property file_type SystemVerilog [get_files [glob [file join $hdl_dir "*.v"]]]
update_compile_order -fileset sources_1

# Create Block Design
create_bd_design $bd_name
current_bd_design $bd_name

# ------------------------------------------------------------------------------
# 1. Processing System 7 (MicroZed Configuration)
# ------------------------------------------------------------------------------
set ps7 [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7]

set_property -dict [list \
    CONFIG.PCW_PRESET_BANK0_VOLTAGE {LVCMOS 3.3V} \
    CONFIG.PCW_PRESET_BANK1_VOLTAGE {LVCMOS 1.8V} \
    CONFIG.PCW_PACKAGE_NAME {clg400} \
    CONFIG.PCW_USE_M_AXI_GP0 {1} \
    CONFIG.PCW_USE_S_AXI_HP0 {1} \
    CONFIG.PCW_S_AXI_HP0_DATA_WIDTH {64} \
    CONFIG.PCW_USE_FABRIC_INTERRUPT {1} \
    CONFIG.PCW_IRQ_F2P_INTR {1} \
    CONFIG.PCW_EN_CLK0_PORT {1} \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {125.0} \
    CONFIG.PCW_EN_RST0_PORT {1} \
    CONFIG.PCW_UIPARAM_DDR_ENABLE {1} \
    CONFIG.PCW_UIPARAM_DDR_MEMORY_TYPE {DDR 3 (Low Voltage)} \
    CONFIG.PCW_UIPARAM_DDR_PARTNO {MT41K256M16 RE-125} \
    CONFIG.PCW_UIPARAM_DDR_BUS_WIDTH {32 Bit} \
    CONFIG.PCW_UIPARAM_DDR_DEVICE_CAPACITY {4096Mb} \
    CONFIG.PCW_UIPARAM_DDR_SPEED_BIN {DDR3_1066F} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_0 {0.048} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_1 {0.034} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_2 {0.000} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_3 {0.000} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY0 {0.294} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY1 {0.298} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY2 {0.338} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY3 {0.334} \
    CONFIG.PCW_UART0_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_UART0_UART0_IO {EMIO} \
    CONFIG.PCW_UART1_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_UART1_UART1_IO {MIO 48 .. 49} \
    CONFIG.PCW_ENET0_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_ENET0_ENET0_IO {MIO 16 .. 27} \
    CONFIG.PCW_ENET0_GRP_MDIO_ENABLE {1} \
    CONFIG.PCW_ENET0_GRP_MDIO_IO {MIO 52 .. 53} \
    CONFIG.PCW_SD0_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_SD0_SD0_IO {MIO 40 .. 45} \
    CONFIG.PCW_SD0_GRP_CD_ENABLE {1} \
    CONFIG.PCW_SD0_GRP_CD_IO {MIO 46} \
    CONFIG.PCW_USB0_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_USB0_USB0_IO {MIO 28 .. 39} \
    CONFIG.PCW_USB0_RESET_ENABLE {1} \
    CONFIG.PCW_USB0_RESET_IO {MIO 7} \
    CONFIG.PCW_QSPI_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_QSPI_QSPI_IO {MIO 1 .. 6} \
] $ps7

# ------------------------------------------------------------------------------
# 2. Reset Generator for PS 100 MHz Domain
# ------------------------------------------------------------------------------
set rst_ps_100m [create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_ps_100m]

connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins rst_ps_100m/slowest_sync_clk]
connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_pins rst_ps_100m/ext_reset_in]

# ------------------------------------------------------------------------------
# 3. WiFiSDR Top-Level Module Reference
# ------------------------------------------------------------------------------
set wifisdr [create_bd_cell -type module -reference wifisdr_ip_top wifisdr]

connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins wifisdr/s_axi_aclk]
connect_bd_net [get_bd_pins rst_ps_100m/peripheral_aresetn] [get_bd_pins wifisdr/s_axi_aresetn]

# External physical pins
create_bd_port -dir I -type clk -freq_hz 20000000 clk_20m
connect_bd_net [get_bd_ports clk_20m] [get_bd_pins wifisdr/clk_20m]

create_bd_port -dir I -from 7 -to 0 lane0_data
connect_bd_net [get_bd_ports lane0_data] [get_bd_pins wifisdr/lane0_data]

create_bd_port -dir I -from 7 -to 0 lane1_data
connect_bd_net [get_bd_ports lane1_data] [get_bd_pins wifisdr/lane1_data]

# External Hardware Reset & Boot Strapping Lines to ESP32-S3 (EN & GPIO 0)
create_bd_port -dir O esp_rst_n
connect_bd_net [get_bd_ports esp_rst_n] [get_bd_pins wifisdr/esp_rst_n]

create_bd_port -dir O esp_boot_n
connect_bd_net [get_bd_ports esp_boot_n] [get_bd_pins wifisdr/esp_boot_n]

# External UART0 EMIO lines to ESP32-S3 (GPIO 44 RX, GPIO 43 TX)
create_bd_port -dir O uart0_tx
connect_bd_net [get_bd_ports uart0_tx] [get_bd_pins ps7/UART0_TX]

create_bd_port -dir I uart0_rx
connect_bd_net [get_bd_ports uart0_rx] [get_bd_pins ps7/UART0_RX]

# ------------------------------------------------------------------------------
# 4. AXI Direct Memory Access (AXI DMA) Engine
# ------------------------------------------------------------------------------
set dma [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma:7.1 dma]

set_property -dict [list \
    CONFIG.c_include_sg {1} \
    CONFIG.c_sg_include_stscntrl_strm {0} \
    CONFIG.c_include_mm2s {0} \
    CONFIG.c_include_s2mm {1} \
    CONFIG.c_s2mm_burst_size {64} \
    CONFIG.c_m_axi_s2mm_data_width {64} \
    CONFIG.c_s_axis_s2mm_tdata_width {32} \
    CONFIG.c_sg_length_width {23} \
] $dma

# Asynchronous AXI4-Stream FIFO: wifisdr 80 MHz (ESP32-derived MMCM clock) -> PS 100 MHz.
# The whole DMA/HP0 path runs from the PS FCLK_CLK0 so an ESP32 reset / missing
# forwarded clock can never freeze the AXI fabric.
set axis_cdc [create_bd_cell -type ip -vlnv xilinx.com:ip:axis_data_fifo:2.0 axis_cdc]
set_property -dict [list \
    CONFIG.IS_ACLK_ASYNC {1} \
    CONFIG.FIFO_DEPTH {16384} \
    CONFIG.TDATA_NUM_BYTES {4} \
    CONFIG.HAS_TKEEP {1} \
    CONFIG.HAS_TLAST {1} \
    CONFIG.SYNCHRONIZATION_STAGES {3} \
] $axis_cdc

connect_bd_intf_net [get_bd_intf_pins wifisdr/m_axis] [get_bd_intf_pins axis_cdc/S_AXIS]
connect_bd_intf_net [get_bd_intf_pins axis_cdc/M_AXIS] [get_bd_intf_pins dma/S_AXIS_S2MM]

connect_bd_net [get_bd_pins wifisdr/m_axis_aclk]    [get_bd_pins axis_cdc/s_axis_aclk]
connect_bd_net [get_bd_pins ps7/FCLK_CLK0]          [get_bd_pins axis_cdc/m_axis_aclk]
connect_bd_net [get_bd_pins wifisdr/m_axis_aresetn] [get_bd_pins axis_cdc/s_axis_aresetn]

# Clocks and resets to DMA (everything on the PS 100 MHz clock)
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins dma/s_axi_lite_aclk]
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins dma/m_axi_sg_aclk]
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins dma/m_axi_s2mm_aclk]
connect_bd_net [get_bd_pins rst_ps_100m/peripheral_aresetn] [get_bd_pins dma/axi_resetn]

# Connect DMA S2MM Interrupt to PS Fabric Interrupt
connect_bd_net [get_bd_pins dma/s2mm_introut] [get_bd_pins ps7/IRQ_F2P]

# ------------------------------------------------------------------------------
# 5. AXI SmartConnect for General Purpose (GP0) Master
# ------------------------------------------------------------------------------
set smc_gp [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smc_gp]
set_property CONFIG.NUM_SI {1} $smc_gp
set_property CONFIG.NUM_MI {2} $smc_gp

connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins smc_gp/aclk]
connect_bd_net [get_bd_pins rst_ps_100m/peripheral_aresetn] [get_bd_pins smc_gp/aresetn]
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins ps7/M_AXI_GP0_ACLK]

# PS GP0 -> SmartConnect -> Slaves
connect_bd_intf_net [get_bd_intf_pins ps7/M_AXI_GP0] [get_bd_intf_pins smc_gp/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins smc_gp/M00_AXI] [get_bd_intf_pins dma/S_AXI_LITE]
connect_bd_intf_net [get_bd_intf_pins smc_gp/M01_AXI] [get_bd_intf_pins wifisdr/s_axi]

# ------------------------------------------------------------------------------
# 6. AXI SmartConnect for High-Performance (HP0) Slave
# ------------------------------------------------------------------------------
set smc_hp [create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 smc_hp]
set_property CONFIG.NUM_SI {2} $smc_hp
set_property CONFIG.NUM_MI {1} $smc_hp
set_property CONFIG.NUM_CLKS {1} $smc_hp

# Single 100 MHz domain (PS FCLK_CLK0) for SG, S2MM and HP0
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins smc_hp/aclk]
connect_bd_net [get_bd_pins rst_ps_100m/peripheral_aresetn] [get_bd_pins smc_hp/aresetn]
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins ps7/S_AXI_HP0_ACLK]

# DMA Masters -> SmartConnect -> PS HP0
connect_bd_intf_net [get_bd_intf_pins dma/M_AXI_SG] [get_bd_intf_pins smc_hp/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins dma/M_AXI_S2MM] [get_bd_intf_pins smc_hp/S01_AXI]
connect_bd_intf_net [get_bd_intf_pins smc_hp/M00_AXI] [get_bd_intf_pins ps7/S_AXI_HP0]

# ------------------------------------------------------------------------------
# 7. Memory Addressing Map
# ------------------------------------------------------------------------------
# AXI DMA Control Registers at 0x40400000 (64K)
create_bd_addr_seg -range 0x00010000 -offset 0x40400000 [get_bd_addr_spaces ps7/Data] [get_bd_addr_segs dma/S_AXI_LITE/Reg] SEG_dma_Reg

# WiFiSDR Control/Status Registers at 0x43C00000 (64K)
create_bd_addr_seg -range 0x00010000 -offset 0x43C00000 [get_bd_addr_spaces ps7/Data] [get_bd_addr_segs wifisdr/s_axi/reg0] SEG_wifisdr_reg0

# DMA Scatter-Gather Master -> DDR (1 GB)
create_bd_addr_seg -range 0x40000000 -offset 0x00000000 [get_bd_addr_spaces dma/Data_SG] [get_bd_addr_segs ps7/S_AXI_HP0/HP0_DDR_LOWOCM] SEG_ps7_HP0_DDR_SG

# DMA S2MM Master -> DDR (1 GB)
create_bd_addr_seg -range 0x40000000 -offset 0x00000000 [get_bd_addr_spaces dma/Data_S2MM] [get_bd_addr_segs ps7/S_AXI_HP0/HP0_DDR_LOWOCM] SEG_ps7_HP0_DDR_S2MM

# ------------------------------------------------------------------------------
# 8. Validation & HDL Wrapper Generation
# ------------------------------------------------------------------------------
validate_bd_design
save_bd_design

set bd_file [get_files ${bd_name}.bd]
set wrapper_file [make_wrapper -files $bd_file -top]
add_files -norecurse $wrapper_file
update_compile_order -fileset sources_1

puts "=== WiFiSDR Block Design Created & Validated Successfully! ==="
