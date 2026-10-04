// ==============================================================================
// WiFiSDR Top-Level Processing Pipeline & AXI4-Stream Master
// Combines MMCM, eSpDR IDDR link_input, link_lane, link_unpack, reorder,
// Test Pattern Generator, and AXI-Stream Output.
// ==============================================================================

`timescale 1ns / 1ps
`include "protocol.vh"

module wifisdr_axis_top (
    // External Physical Pins from ESP32-S3
    input  wire        clk_20m,            // 20 MHz from ESP32-S3 GPIO 41 (MRCC Pin)
    input  wire [7:0]  lane0_data,         // Lane 0 GPIOs (Core 0: GPIO 4,5,6,7,15,16,17,18)
    input  wire [7:0]  lane1_data,         // Lane 1 GPIOs (Core 1: GPIO 3,46,9,10,11,12,13,14)
    input  wire        sys_rst,            // System reset

    // Control & Configuration
    input  wire        cfg_test_mode_en,   // 1 = Enable synthetic test pattern generator
    input  wire [1:0]  cfg_test_mode_sel,  // 00=Ramp, 01=Tone, 10=PRBS
    input  wire [7:0]  cfg_test_rate_div,  // Test pattern rate divider

    // Status & Diagnostics
    output wire        stat_pll_locked,    // MMCM lock status
    output wire [31:0] stat_frame_count,   // Received units count
    output wire [31:0] stat_current_seq,   // Latest sequence ID
    output wire        stat_crc_mismatch,  // Sticky: framing / checksum / reorder error
    output wire        stat_frame_active,  // Stream in progress

    // AXI4-Stream Master Output (to AXI DMA S2MM via axis_cdc)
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
    // 1. Clock Generation Core (MMCM: 20 MHz -> 240 MHz, 120 MHz, 50 MHz)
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
    // 2. Link Input Capture (16 pins -> IDDR at 240 MHz -> 64-bit pair at 120 MHz)
    // -------------------------------------------------------------------------
    wire [15:0] link_bus = {lane1_data, lane0_data};
    wire        pair_valid;
    wire [63:0] pair_samples;
    wire [31:0] input_overflow;

    link_input input_inst (
        .link         (link_bus),
        .sample_clk   (clk_240m),
        .clk          (clk_120m),
        .reset        (r_rst_120),
        .clear        (r_rst_120),
        .run          (mmcm_locked),
        .deskew_ready (),
        .pair_valid   (pair_valid),
        .pair         (pair_samples),
        .overflow     (input_overflow)
    );

    // -------------------------------------------------------------------------
    // 3. Lane Receivers (x2) - Decode 240-cycle marker, 91-cycle cadence, checksum
    // -------------------------------------------------------------------------
    wire [31:0] samples_lane0 = {pair_samples[55:48], pair_samples[39:32], pair_samples[23:16], pair_samples[7:0]};
    wire [31:0] samples_lane1 = {pair_samples[63:56], pair_samples[47:40], pair_samples[31:24], pair_samples[15:8]};

    wire        lane0_byte_valid, lane1_byte_valid;
    wire [7:0]  lane0_byte_val,   lane1_byte_val;
    wire [15:0] lane0_byte_idx,   lane1_byte_idx;
    wire [31:0] lane0_seq,        lane1_seq;
    wire        lane0_unit_valid, lane1_unit_valid;
    wire [13:0] lane0_first,      lane1_first;
    wire [13:0] lane0_count,      lane1_count;
    wire [3:0]  lane0_head_pairs, lane1_head_pairs;
    wire [3:0]  lane0_tail_pairs, lane1_tail_pairs;
    wire [10:0] lane0_total_grp,  lane1_total_grp;

    wire [31:0] lane0_units,      lane1_units;
    wire [31:0] lane0_framing_err, lane1_framing_err;
    wire [31:0] lane0_csum_err,   lane1_csum_err;
    wire [31:0] lane0_end_err,    lane1_end_err;

    link_lane #(.LANE(0)) lane0_inst (
        .clk           (clk_120m),
        .reset         (r_rst_120),
        .run           (mmcm_locked),
        .data_late     (8'h00),
        .pair_valid    (pair_valid),
        .samples       (samples_lane0),
        .byte_valid    (lane0_byte_valid),
        .byte_value    (lane0_byte_val),
        .byte_index    (lane0_byte_idx),
        .sequence_word (lane0_seq),
        .unit_valid    (lane0_unit_valid),
        .unit_first    (lane0_first),
        .unit_count    (lane0_count),
        .head_pairs    (lane0_head_pairs),
        .tail_pairs    (lane0_tail_pairs),
        .total_groups  (lane0_total_grp),
        .units         (lane0_units),
        .framing_errors(lane0_framing_err),
        .checksum_errors(lane0_csum_err),
        .end_marker_errors(lane0_end_err),
        .marker_bit_errors()
    );

    link_lane #(.LANE(1)) lane1_inst (
        .clk           (clk_120m),
        .reset         (r_rst_120),
        .run           (mmcm_locked),
        .data_late     (8'h00),
        .pair_valid    (pair_valid),
        .samples       (samples_lane1),
        .byte_valid    (lane1_byte_valid),
        .byte_value    (lane1_byte_val),
        .byte_index    (lane1_byte_idx),
        .sequence_word (lane1_seq),
        .unit_valid    (lane1_unit_valid),
        .unit_first    (lane1_first),
        .unit_count    (lane1_count),
        .head_pairs    (lane1_head_pairs),
        .tail_pairs    (lane1_tail_pairs),
        .total_groups  (lane1_total_grp),
        .units         (lane1_units),
        .framing_errors(lane1_framing_err),
        .checksum_errors(lane1_csum_err),
        .end_marker_errors(lane1_end_err),
        .marker_bit_errors()
    );

    // -------------------------------------------------------------------------
    // 4. Group Unpackers (x2) - 40 bytes -> 16 pairs (20-bit {Q[9:0], I[9:0]})
    // -------------------------------------------------------------------------
    wire        unpack0_valid, unpack1_valid;
    wire [19:0] unpack0_pair,  unpack1_pair;
    wire        unpack0_last,  unpack1_last;
    wire [31:0] unpack0_err,   unpack1_err;

    link_unpack unpack0_inst (
        .clk          (clk_120m),
        .reset        (r_rst_120),
        .byte_valid   (lane0_byte_valid),
        .byte_value   (lane0_byte_val),
        .byte_index   (lane0_byte_idx),
        .head_pairs   (lane0_head_pairs),
        .tail_pairs   (lane0_tail_pairs),
        .total_groups (lane0_total_grp),
        .pair_valid   (unpack0_valid),
        .pair         (unpack0_pair),
        .last         (unpack0_last),
        .errors       (unpack0_err)
    );

    link_unpack unpack1_inst (
        .clk          (clk_120m),
        .reset        (r_rst_120),
        .byte_valid   (lane1_byte_valid),
        .byte_value   (lane1_byte_val),
        .byte_index   (lane1_byte_idx),
        .head_pairs   (lane1_head_pairs),
        .tail_pairs   (lane1_tail_pairs),
        .total_groups (lane1_total_grp),
        .pair_valid   (unpack1_valid),
        .pair         (unpack1_pair),
        .last         (unpack1_last),
        .errors       (unpack1_err)
    );

    // -------------------------------------------------------------------------
    // 5. Reorder Engine - Buffers & Merges Alternating Units in Chronological Order
    // -------------------------------------------------------------------------
    wire        reorder_out_valid;
    wire        reorder_out_ready;
    wire [19:0] reorder_pair;
    wire [31:0] reorder_lost, reorder_discarded;

    reorder #(
        .ADDR_BITS(14)
    ) reorder_inst (
        .clk            (clk_120m),
        .reset          (r_rst_120),
        .valid          ({unpack1_valid, unpack0_valid}),
        .last           ({unpack1_last, unpack0_last}),
        .pair0          (unpack0_pair),
        .pair1          (unpack1_pair),
        .unit_valid     ({lane1_unit_valid, lane0_unit_valid}),
        .unit_sequence0 (lane0_seq),
        .unit_sequence1 (lane1_seq),
        .unit_first0    (lane0_first),
        .unit_first1    (lane1_first),
        .unit_count0    (lane0_count),
        .unit_count1    (lane1_count),
        .out_valid      (reorder_out_valid),
        .out_ready      (reorder_out_ready),
        .out_pair       (reorder_pair),
        .skip_valid     (),
        .skip_ready     (1'b1),
        .skip_pairs     (),
        .overflow0      (),
        .overflow1      (),
        .lost_units     (reorder_lost),
        .discarded_units(reorder_discarded),
        .peak0          (),
        .peak1          ()
    );

    // -------------------------------------------------------------------------
    // 6. Sign Extension & Packet Formatting (10-bit -> 16-bit)
    // -------------------------------------------------------------------------
    // Format: pair[9:0] = I (10-bit signed), pair[19:10] = Q (10-bit signed)
    wire [15:0] live_sample_i = {{6{reorder_pair[9]}},  reorder_pair[9:0]};
    wire [15:0] live_sample_q = {{6{reorder_pair[19]}}, reorder_pair[19:10]};
    wire        live_sample_valid = reorder_out_valid;

    // Packet counter: generate TLAST every 16,384 samples for AXI DMA S2MM descriptor length
    reg [13:0] packet_sample_cnt = 0;
    reg        live_sample_last  = 0;

    always @(posedge clk_120m) begin
        if (r_rst_120) begin
            packet_sample_cnt <= 0;
            live_sample_last  <= 0;
        end else if (live_sample_valid && reorder_out_ready) begin
            if (packet_sample_cnt == 14'd16383) begin
                packet_sample_cnt <= 0;
                live_sample_last  <= 1'b1;
            end else begin
                packet_sample_cnt <= packet_sample_cnt + 1'b1;
                live_sample_last  <= 1'b0;
            end
        end else begin
            live_sample_last <= 1'b0;
        end
    end

    // -------------------------------------------------------------------------
    // 7. On-Demand Synthetic Test Pattern Generator (for Host / DMA verification)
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
    // 8. Source Multiplexer & AXI4-Stream Output Stage
    // -------------------------------------------------------------------------
    wire [15:0] mux_sample_i     = cfg_test_mode_en ? test_sample_i     : live_sample_i;
    wire [15:0] mux_sample_q     = cfg_test_mode_en ? test_sample_q     : live_sample_q;
    wire        mux_sample_valid = cfg_test_mode_en ? test_sample_valid : live_sample_valid;
    wire        mux_sample_last  = cfg_test_mode_en ? test_sample_last  : live_sample_last;

    wire out_overflow;
    wire [31:0] out_drop_count;

    wifisdr_axis_out axis_out_inst (
        .clk           (clk_120m),
        .resetn        (~r_rst_120),
        .in_data       ({mux_sample_q, mux_sample_i}),
        .in_valid      (mux_sample_valid),
        .in_last       (mux_sample_last),
        .m_axis_tdata  (m_axis_tdata),
        .m_axis_tvalid (m_axis_tvalid),
        .m_axis_tready (m_axis_tready),
        .m_axis_tlast  (m_axis_tlast),
        .drop_count    (out_drop_count),
        .overflow_flag (out_overflow)
    );

    assign reorder_out_ready = cfg_test_mode_en ? 1'b1 : m_axis_tready;
    assign m_axis_tkeep      = 4'b1111;

    // Status diagnostics
    assign stat_frame_count  = lane0_units + lane1_units;
    assign stat_current_seq  = (lane1_units > lane0_units) ? lane1_seq : lane0_seq;
    assign stat_crc_mismatch = (lane0_csum_err != 0) | (lane1_csum_err != 0) |
                               (lane0_framing_err != 0) | (lane1_framing_err != 0) |
                               (reorder_lost != 0) | out_overflow;
    assign stat_frame_active = (lane0_unit_valid | lane1_unit_valid | live_sample_valid);

endmodule
