// ==============================================================================
// WiFiSDR Top-Level Processing Pipeline & AXI4-Stream Master
// Combines MMCM, Deserializer, Depacker, Test Pattern Generator, and AXI-Stream Output
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_axis_top (
    // External Physical Pins from ESP32-S3
    input  wire        clk_20m,            // 20 MHz from ESP32-S3 GPIO 41 (MRCC Pin)
    input  wire [7:0]  lane0_data,         // Lane 0 GPIOs (Core 0)
    input  wire [7:0]  lane1_data,         // Lane 1 GPIOs (Core 1)
    input  wire        sys_rst,            // System reset

    // Control & Configuration
    input  wire        cfg_test_mode_en,   // 1 = Enable synthetic test pattern generator
    input  wire [1:0]  cfg_test_mode_sel,  // 00=Ramp, 01=Tone, 10=PRBS
    input  wire [7:0]  cfg_test_rate_div,  // Test pattern rate divider

    // Status & Diagnostics
    output wire        stat_pll_locked,    // MMCM lock status
    output wire [31:0] stat_frame_count,   // Received frames count
    output wire [31:0] stat_current_seq,   // Latest sequence ID
    output wire        stat_crc_mismatch,  // Integrity check indicator
    output wire        stat_frame_active,  // Frame in progress

    // AXI4-Stream Master Output (to AXI DMA S2MM)
    output wire        m_axis_aclk,        // 120 MHz AXI-Stream clock
    output wire        m_axis_aresetn,     // Active-low AXI reset
    output wire [31:0] m_axis_tdata,       // {Q[15:0], I[15:0]}
    output wire [3:0]  m_axis_tkeep,       // Byte qualifiers (all 1s)
    output wire        m_axis_tvalid,      // Transfer valid
    input  wire        m_axis_tready,      // Slave ready
    output wire        m_axis_tlast        // Packet boundary
);

    // Clocking outputs
    wire clk_240m;
    wire clk_120m;
    wire clk_50m;
    wire mmcm_locked;

    assign m_axis_aclk     = clk_120m;
    assign m_axis_aresetn  = mmcm_locked & ~sys_rst;
    assign stat_pll_locked = mmcm_locked;

    // Reset synchronizer for 120 MHz domain
    reg r_rst_120_d1, r_rst_120;
    always @(posedge clk_120m or posedge sys_rst or negedge mmcm_locked) begin
        if (sys_rst || !mmcm_locked) begin
            r_rst_120_d1 <= 1'b1;
            r_rst_120    <= 1'b1;
        end else begin
            r_rst_120_d1 <= 1'b0;
            r_rst_120    <= r_rst_120_d1;
        end
    end

    // -------------------------------------------------------------------------
    // 1. Clock Generation Core (MMCM)
    // -------------------------------------------------------------------------
    wifisdr_pll pll_inst (
        .clk_in20m (clk_20m),
        .reset     (sys_rst),
        .clk_240m  (clk_240m),
        .clk_120m  (clk_120m),
        .clk_50m   (clk_50m),
        .locked    (mmcm_locked)
    );

    // -------------------------------------------------------------------------
    // 2. Bus Deserializer & Sync Detection
    // -------------------------------------------------------------------------
    wire [7:0] deser_l0_byte, deser_l1_byte;
    wire       deser_l0_valid, deser_l1_valid;
    wire       deser_l0_sync, deser_l1_sync;

    wifisdr_deserializer deser_inst (
        .clk_240m    (clk_240m),
        .clk_120m    (clk_120m),
        .reset       (r_rst_120),
        .lane0_pins  (lane0_data),
        .lane1_pins  (lane1_data),
        .lane0_byte  (deser_l0_byte),
        .lane0_valid (deser_l0_valid),
        .lane0_sync  (deser_l0_sync),
        .lane1_byte  (deser_l1_byte),
        .lane1_valid (deser_l1_valid),
        .lane1_sync  (deser_l1_sync)
    );

    // -------------------------------------------------------------------------
    // 3. Sample Depacker & CRC Checker
    // -------------------------------------------------------------------------
    wire [15:0] live_sample_i, live_sample_q;
    wire        live_sample_valid, live_sample_last;

    wifisdr_depacker depacker_inst (
        .clk_120m     (clk_120m),
        .reset        (r_rst_120),
        .lane0_byte   (deser_l0_byte),
        .lane1_byte   (deser_l1_byte),
        .lane0_valid  (deser_l0_valid),
        .lane0_sync   (deser_l0_sync),
        .sample_i     (live_sample_i),
        .sample_q     (live_sample_q),
        .sample_valid (live_sample_valid),
        .sample_last  (live_sample_last),
        .current_seq  (stat_current_seq),
        .frame_count  (stat_frame_count),
        .crc_mismatch (stat_crc_mismatch),
        .frame_active (stat_frame_active)
    );

    // -------------------------------------------------------------------------
    // 4. On-Demand Synthetic Test Pattern Generator (for Debugging)
    // -------------------------------------------------------------------------
    wire [15:0] test_sample_i, test_sample_q;
    wire        test_sample_valid, test_sample_last;

    wifisdr_test_pattern test_gen_inst (
        .clk           (clk_120m),
        .reset         (r_rst_120),
        .enable        (cfg_test_mode_en),
        .mode          (cfg_test_mode_sel),
        .rate_div      (cfg_test_rate_div),
        .pattern_i     (test_sample_i),
        .pattern_q     (test_sample_q),
        .pattern_valid (test_sample_valid),
        .pattern_last  (test_sample_last)
    );

    // -------------------------------------------------------------------------
    // 5. Source Multiplexer & AXI4-Stream Output
    // -------------------------------------------------------------------------
    wire [15:0] mux_sample_i     = cfg_test_mode_en ? test_sample_i     : live_sample_i;
    wire [15:0] mux_sample_q     = cfg_test_mode_en ? test_sample_q     : live_sample_q;
    wire        mux_sample_valid = cfg_test_mode_en ? test_sample_valid : live_sample_valid;
    wire        mux_sample_last  = cfg_test_mode_en ? test_sample_last  : live_sample_last;

    // Pack into standard SDR 32-bit format: {Q[15:0], I[15:0]}
    assign m_axis_tdata  = {mux_sample_q, mux_sample_i};
    assign m_axis_tkeep  = 4'b1111;
    assign m_axis_tvalid = mux_sample_valid & m_axis_aresetn;
    assign m_axis_tlast  = mux_sample_last;

endmodule
