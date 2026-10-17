// ==============================================================================
// WiFiSDR IP Top-Level Block Design Integration Wrapper
// Wraps wifisdr_axis_top and wifisdr_ctrl_axi with standard Vivado bus interfaces:
//   - S_AXI_LITE: Control and status registers (Base address mapped in PS7 M_AXI_GP0)
//   - M_AXIS: Complex IQ stream {Q[15:0], I[15:0]} to AXI DMA S2MM
//   - External Ports: clk_20m (MRCC), lane0_data[7:0], lane1_data[7:0]
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_ip_top (
    // External Physical Pins from ESP32-S3
    input  wire        clk_20m,            // Forwarded clock (MRCC pin U18)
    input  wire [7:0]  lane0_data,         // Core 0 GPIOs (Bank 34 J5)
    input  wire [7:0]  lane1_data,         // Core 1 GPIOs (Bank 34 J5)

    // AXI-Lite Control Slave Interface (Clocked by PS FCLK, e.g., 100 MHz)
    input  wire        s_axi_aclk,
    input  wire        s_axi_aresetn,
    input  wire [5:0]  s_axi_awaddr,
    input  wire [2:0]  s_axi_awprot,
    input  wire        s_axi_awvalid,
    output wire        s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output wire        s_axi_wready,
    output wire [1:0]  s_axi_bresp,
    output wire        s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [5:0]  s_axi_araddr,
    input  wire [2:0]  s_axi_arprot,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,
    output wire [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output wire        s_axi_rvalid,
    input  wire        s_axi_rready,

    // AXI4-Stream Master Interface (Clocked by recovered 120 MHz clk_120m)
    (* X_INTERFACE_PARAMETER = "FREQ_HZ 120000000" *)
    output wire        m_axis_aclk,        // 120 MHz stream clock output to AXI DMA
    output wire        m_axis_aresetn,     // Active-low stream reset
    output wire [31:0] m_axis_tdata,       // Complex IQ {Q[15:0], I[15:0]}
    output wire [3:0]  m_axis_tkeep,       // Byte qualifiers (all 1s)
    output wire        m_axis_tvalid,      // Transfer valid
    input  wire        m_axis_tready,      // Transfer ready (backpressure from DMA)
    output wire        m_axis_tlast,       // Packet boundary (16,384 samples)

    // Dedicated Hardware Reset & Boot Strapping Lines to ESP32-S3
    output wire        esp_rst_n,
    output wire        esp_boot_n
);

    // Control wires from AXI-Lite register block
    wire       cfg_test_mode_en;
    wire [1:0] cfg_test_mode_sel;
    wire       cfg_esp_rst_n;
    wire       cfg_esp_boot_n;
    wire [7:0] cfg_test_rate_div;
    wire       cfg_soft_rst;
    wire [7:0] cfg_decim_rate;
    wire [7:0] cfg_lane0_data_late;
    wire [7:0] cfg_lane1_data_late;
    wire [3:0] cfg_pin_err_sel;
    wire       cfg_subadc_en;
    wire [3:0] cfg_subadc_shift;
    wire       cfg_subadc_clear;

    // Dynamic Phase Shift wires
    wire       ps_en;
    wire       ps_incdec;
    wire       ps_done;

    assign esp_rst_n  = cfg_esp_rst_n;
    assign esp_boot_n = cfg_esp_boot_n;

    // Status wires from streaming pipeline
    wire        stat_pll_locked;
    wire [31:0] stat_frame_count;
    wire [31:0] stat_current_seq;
    wire        stat_crc_mismatch;
    wire        stat_frame_active;
    wire [31:0] stat_reorder_diag;
    wire [31:0] stat_link_errs;
    wire [31:0] stat_fifo_diag;
    wire [31:0] stat_pin_err_cnt;
    wire [31:0] stat_end_errs;

    // Resets: Dedicated PLL reset (only on AXI bus reset) and datapath pipeline reset
    wire pll_rst  = ~s_axi_aresetn;
    wire pipe_rst = ~s_axi_aresetn | cfg_soft_rst;

    // -------------------------------------------------------------------------
    // AXI-Lite Register Slave
    // -------------------------------------------------------------------------
    wifisdr_ctrl_axi ctrl_inst (
        .s_axi_aclk          (s_axi_aclk),
        .s_axi_aresetn       (s_axi_aresetn),
        .s_axi_awaddr        (s_axi_awaddr),
        .s_axi_awprot        (s_axi_awprot),
        .s_axi_awvalid       (s_axi_awvalid),
        .s_axi_awready       (s_axi_awready),
        .s_axi_wdata         (s_axi_wdata),
        .s_axi_wstrb         (s_axi_wstrb),
        .s_axi_wvalid        (s_axi_wvalid),
        .s_axi_wready        (s_axi_wready),
        .s_axi_bresp         (s_axi_bresp),
        .s_axi_bvalid        (s_axi_bvalid),
        .s_axi_bready        (s_axi_bready),
        .s_axi_araddr        (s_axi_araddr),
        .s_axi_arprot        (s_axi_arprot),
        .s_axi_arvalid       (s_axi_arvalid),
        .s_axi_arready       (s_axi_arready),
        .s_axi_rdata         (s_axi_rdata),
        .s_axi_rresp         (s_axi_rresp),
        .s_axi_rvalid        (s_axi_rvalid),
        .s_axi_rready        (s_axi_rready),
        .cfg_test_mode_en    (cfg_test_mode_en),
        .cfg_test_mode_sel   (cfg_test_mode_sel),
        .cfg_esp_rst_n       (cfg_esp_rst_n),
        .cfg_esp_boot_n      (cfg_esp_boot_n),
        .cfg_test_rate_div   (cfg_test_rate_div),
        .cfg_soft_rst        (cfg_soft_rst),
        .cfg_decim_rate      (cfg_decim_rate),
        .cfg_lane0_data_late (cfg_lane0_data_late),
        .cfg_lane1_data_late (cfg_lane1_data_late),
        .cfg_pin_err_sel     (cfg_pin_err_sel),
        .cfg_subadc_en       (cfg_subadc_en),
        .cfg_subadc_shift    (cfg_subadc_shift),
        .cfg_subadc_clear    (cfg_subadc_clear),
        .ps_en               (ps_en),
        .ps_incdec           (ps_incdec),
        .ps_done             (ps_done),
        .stat_pll_locked     (stat_pll_locked),
        .stat_crc_mismatch   (stat_crc_mismatch),
        .stat_frame_active   (stat_frame_active),
        .stat_frame_count    (stat_frame_count),
        .stat_current_seq    (stat_current_seq),
        .raw_pins            ({lane1_data, lane0_data}),
        .stat_reorder_diag   (stat_reorder_diag),
        .stat_link_errs      (stat_link_errs),
        .stat_fifo_diag      (stat_fifo_diag),
        .stat_pin_err_cnt    (stat_pin_err_cnt),
        .stat_end_errs       (stat_end_errs)
    );

    // -------------------------------------------------------------------------
    // WiFiSDR Streaming Core
    // -------------------------------------------------------------------------
    wifisdr_axis_top axis_top_inst (
        .clk_20m             (clk_20m),
        .lane0_data          (lane0_data),
        .lane1_data          (lane1_data),
        .pll_rst             (pll_rst),
        .sys_rst             (pipe_rst),
        .cfg_test_mode_en    (cfg_test_mode_en),
        .cfg_test_mode_sel   (cfg_test_mode_sel),
        .cfg_test_rate_div   (cfg_test_rate_div),
        .cfg_decim_rate      (cfg_decim_rate),
        .cfg_subadc_en       (cfg_subadc_en),
        .cfg_subadc_shift    (cfg_subadc_shift),
        .cfg_subadc_clear    (cfg_subadc_clear),
        .stat_pll_locked     (stat_pll_locked),
        .stat_frame_count    (stat_frame_count),
        .stat_current_seq    (stat_current_seq),
        .stat_crc_mismatch   (stat_crc_mismatch),
        .stat_frame_active   (stat_frame_active),
        .stat_reorder_diag   (stat_reorder_diag),
        .stat_link_errs      (stat_link_errs),
        .stat_fifo_diag      (stat_fifo_diag),
        .stat_pin_err_cnt    (stat_pin_err_cnt),
        .stat_end_errs       (stat_end_errs),
        .ps_clk              (s_axi_aclk),
        .ps_en               (ps_en),
        .ps_incdec           (ps_incdec),
        .ps_done             (ps_done),
        .cfg_lane0_data_late (cfg_lane0_data_late),
        .cfg_lane1_data_late (cfg_lane1_data_late),
        .cfg_pin_err_sel     (cfg_pin_err_sel),
        .m_axis_aclk         (m_axis_aclk),
        .m_axis_aresetn      (m_axis_aresetn),
        .m_axis_tdata        (m_axis_tdata),
        .m_axis_tkeep        (m_axis_tkeep),
        .m_axis_tvalid       (m_axis_tvalid),
        .m_axis_tready       (m_axis_tready),
        .m_axis_tlast        (m_axis_tlast)
    );

endmodule
