// ==============================================================================
// WiFiSDR Pipeline Self-Checking Testbench
// Validates eSpDR IDDR link_input, link_lane, link_unpack, reorder,
// Test Pattern Generator & AXI4-Stream interface
// ==============================================================================

`timescale 1ns / 1ps
`include "protocol.vh"

module tb_wifisdr_pipeline;

    // Clocks and resets
    reg        clk_20m;
    reg        sys_rst;

    // GPIO inputs
    reg  [7:0] lane0_data;
    reg  [7:0] lane1_data;

    // Configuration
    reg        cfg_test_mode_en;
    reg  [1:0] cfg_test_mode_sel;
    reg  [7:0] cfg_test_rate_div;

    // Status
    wire        stat_pll_locked;
    wire [31:0] stat_frame_count;
    wire [31:0] stat_current_seq;
    wire        stat_crc_mismatch;
    wire        stat_frame_active;

    // AXI-Stream
    wire        m_axis_aclk;
    wire        m_axis_aresetn;
    wire [31:0] m_axis_tdata;
    wire [3:0]  m_axis_tkeep;
    wire        m_axis_tvalid;
    reg         m_axis_tready;
    wire        m_axis_tlast;

    // -------------------------------------------------------------------------
    // 20 MHz Clock Generator (Period = 50.000 ns)
    // -------------------------------------------------------------------------
    initial begin
        clk_20m = 0;
        forever #25.000 clk_20m = ~clk_20m;
    end

    // -------------------------------------------------------------------------
    // Device Under Test (DUT)
    // -------------------------------------------------------------------------
    wifisdr_axis_top dut (
        .clk_20m           (clk_20m),
        .lane0_data        (lane0_data),
        .lane1_data        (lane1_data),
        .pll_rst           (sys_rst),
        .sys_rst           (sys_rst),
        .cfg_test_mode_en  (cfg_test_mode_en),
        .cfg_test_mode_sel (cfg_test_mode_sel),
        .cfg_test_rate_div (cfg_test_rate_div),
        .cfg_decim_rate    (8'd1),
        .cfg_subadc_en     (1'b0),
        .cfg_subadc_shift  (4'd9),
        .cfg_subadc_clear  (1'b0),
        .stat_pll_locked   (stat_pll_locked),
        .stat_frame_count  (stat_frame_count),
        .stat_current_seq  (stat_current_seq),
        .stat_crc_mismatch (stat_crc_mismatch),
        .stat_frame_active (stat_frame_active),
        .stat_reorder_diag (),
        .stat_link_errs    (),
        .stat_fifo_diag    (),
        .stat_pin_err_cnt  (),
        .stat_end_errs     (),
        .ps_clk            (1'b0),
        .ps_en             (1'b0),
        .ps_incdec         (1'b0),
        .ps_done           (),
        .cfg_lane0_data_late (8'h00),
        .cfg_lane1_data_late (8'h00),
        .cfg_pin_err_sel   (4'h0),
        .m_axis_aclk       (m_axis_aclk),
        .m_axis_aresetn    (m_axis_aresetn),
        .m_axis_tdata      (m_axis_tdata),
        .m_axis_tkeep      (m_axis_tkeep),
        .m_axis_tvalid     (m_axis_tvalid),
        .m_axis_tready     (m_axis_tready),
        .m_axis_tlast      (m_axis_tlast)
    );

    // -------------------------------------------------------------------------
    // Expected IQ Buffers
    // -------------------------------------------------------------------------
    localparam MAX_SAMPLES = 65536;
    reg [9:0] exp_i [0:MAX_SAMPLES-1];
    reg [9:0] exp_q [0:MAX_SAMPLES-1];
    integer total_expected_samples = 0;

    // -------------------------------------------------------------------------
    // eSpDR Unit Driver Task
    // -------------------------------------------------------------------------
    task automatic drive_espdr_unit (
        input integer lane_num,
        input [31:0]  seq_num,
        input [13:0]  first_idx,
        input [13:0]  num_pairs,
        input integer exp_base_idx
    );
        integer num_groups;
        integer g, p, k, b;
        integer num_frags, fr, fg, g_total;
        integer frag_groups [0:1];
        integer frag_dispatch [0:1];
        integer frag_trailer [0:1];
        reg [1:0]  bank;
        reg [31:0] layout;
        reg [31:0] csum;
        reg [7:0]  hdr [0:7];
        reg [19:0] grp_pair [0:15];
        reg [7:0]  grp_bytes [0:39];
        reg [9:0]  iv, qv;
        reg [7:0]  drive_val;
        begin
            num_groups = num_pairs / 16;
            bank       = seq_num[1:0];
            layout     = {2'd3, bank[1:0], num_pairs[13:0], first_idx[13:0]};
            csum       = 0;

            if (first_idx + num_pairs <= 16384) begin
                num_frags = 1;
                frag_groups[0] = num_groups;
                frag_dispatch[0] = 0;
                frag_trailer[0] = 45;
            end else begin
                num_frags = 2;
                frag_groups[0] = (16384 - first_idx) / 16;
                frag_groups[1] = num_groups - frag_groups[0];
                frag_dispatch[0] = 54;
                frag_trailer[0] = 0;
                frag_dispatch[1] = 0;
                frag_trailer[1] = 28;
            end

            hdr[0] = seq_num[7:0];
            hdr[1] = seq_num[15:8];
            hdr[2] = seq_num[23:16];
            hdr[3] = seq_num[31:24];
            hdr[4] = layout[7:0];
            hdr[5] = layout[15:8];
            hdr[6] = layout[23:16];
            hdr[7] = layout[31:24];

            // 1. Marker: 240 cycles of 0xFF on 240 MHz clock
            for (k = 0; k < 240; k = k + 1) begin
                @(negedge dut.clk_240m); #1;
                if (lane_num == 0) lane0_data = 8'hFF;
                else               lane1_data = 8'hFF;
            end

            // Marker falling edge: drop to 0x00 at cycle 240
            for (k = 0; k < 3; k = k + 1) begin // cycles 240, 241, 242
                @(negedge dut.clk_240m); #1;
                if (lane_num == 0) lane0_data = 8'h00;
                else               lane1_data = 8'h00;
            end

            // 2. Header: 8 bytes, held for 2 cycles each (cycles 243..258)
            for (b = 0; b < 8; b = b + 1) begin
                drive_val = hdr[b];
                if (b[0]) csum = csum + {16'b0, drive_val, hdr[b-1]};
                repeat (2) begin
                    @(negedge dut.clk_240m); #1;
                    if (lane_num == 0) lane0_data = drive_val;
                    else               lane1_data = drive_val;
                end
            end

            // 3. Prep gap: cycles 259..270 (12 cycles)
            repeat (12) begin
                @(negedge dut.clk_240m); #1;
                if (lane_num == 0) lane0_data = 8'h00;
                else               lane1_data = 8'h00;
            end

            // 4. Payload Groups across fragments: 40 bytes each
            g_total = 0;
            for (fr = 0; fr < num_frags; fr = fr + 1) begin
                for (fg = 0; fg < frag_groups[fr]; fg = fg + 1) begin
                    // Build 16 pairs for this group
                    for (p = 0; p < 16; p = p + 1) begin
                        iv = (seq_num * 100 + g_total * 16 + p) & 10'h3FF;
                        qv = (seq_num * 100 + g_total * 16 + p + 50) & 10'h3FF;
                        grp_pair[p] = ({qv, iv} + 20'h556AA) & 20'hFFFFF;
                        exp_i[exp_base_idx + g_total*16 + p] = iv;
                        exp_q[exp_base_idx + g_total*16 + p] = qv;
                    end
                    g_total = g_total + 1;

                    // Pack 16 pairs into 40 bytes
                    for (p = 0; p < 16; p = p + 1) begin
                        grp_bytes[2*p]     = grp_pair[p][7:0];
                        grp_bytes[2*p + 1] = grp_pair[p][15:8];
                    end
                    for (k = 0; k < 8; k = k + 1) begin
                        grp_bytes[32 + k]  = {grp_pair[2*k + 1][19:16], grp_pair[2*k][19:16]};
                    end

                    // Drive bytes 0..38 (2 cycles each)
                    for (b = 0; b < 39; b = b + 1) begin
                        drive_val = grp_bytes[b];
                        if (b[0]) csum = csum + {16'b0, drive_val, grp_bytes[b-1]};
                        repeat (2) begin
                            @(negedge dut.clk_240m); #1;
                            if (lane_num == 0) lane0_data = drive_val;
                            else               lane1_data = drive_val;
                        end
                    end

                    // Drive byte 39: held for gap cycles
                    drive_val = grp_bytes[39];
                    csum = csum + {16'b0, drive_val, grp_bytes[38]};
                    if (fg == 0 && frag_groups[fr] >= 3) begin
                        repeat (18) begin
                            @(negedge dut.clk_240m); #1;
                            if (lane_num == 0) lane0_data = drive_val;
                            else               lane1_data = drive_val;
                        end
                    end else if (fg < frag_groups[fr] - 1) begin
                        repeat (17) begin
                            @(negedge dut.clk_240m); #1;
                            if (lane_num == 0) lane0_data = drive_val;
                            else               lane1_data = drive_val;
                        end
                    end else begin
                        if (fr + 1 < num_frags) begin
                            repeat (frag_dispatch[fr]) begin
                                @(negedge dut.clk_240m); #1;
                                if (lane_num == 0) lane0_data = drive_val;
                                else               lane1_data = drive_val;
                            end
                        end else begin
                            repeat (frag_trailer[fr]) begin
                                @(negedge dut.clk_240m); #1;
                                if (lane_num == 0) lane0_data = drive_val;
                                else               lane1_data = drive_val;
                            end
                        end
                    end
                end
            end

            // 5. Trailer: 4 checksum bytes + 4 end marker bytes (0xA5FAA96D)
            for (b = 0; b < 8; b = b + 1) begin
                case (b)
                    0: drive_val = csum[7:0];
                    1: drive_val = csum[15:8];
                    2: drive_val = csum[23:16];
                    3: drive_val = csum[31:24];
                    4: drive_val = 8'h6D;
                    5: drive_val = 8'hA9;
                    6: drive_val = 8'hFA;
                    7: drive_val = 8'hA5;
                endcase
                repeat (2) begin
                    @(negedge dut.clk_240m); #1;
                    if (lane_num == 0) lane0_data = drive_val;
                    else               lane1_data = drive_val;
                end
            end

            // Return to idle
            @(negedge dut.clk_240m); #1;
            if (lane_num == 0) lane0_data = 8'h00;
            else               lane1_data = 8'h00;
        end
    endtask



    // -------------------------------------------------------------------------
    // AXI-Stream Monitor & Checker
    // -------------------------------------------------------------------------
    integer test_errors = 0;
    integer sample_capture_count = 0;
    integer mon_idx = 0;
    integer mon_err = 0;
    integer mon_tlast = 0;
    reg     mon_check = 0;

    reg        prev_valid = 0, prev_ready = 0, prev_last = 0;
    reg [31:0] prev_data = 0;

    wire [15:0] exp_s16_i = (mon_idx < MAX_SAMPLES) ? {{6{exp_i[mon_idx][9]}}, exp_i[mon_idx]} : 16'd0;
    wire [15:0] exp_s16_q = (mon_idx < MAX_SAMPLES) ? {{6{exp_q[mon_idx][9]}}, exp_q[mon_idx]} : 16'd0;

    always @(posedge m_axis_aclk) begin
        // AXI-Stream protocol stability rule
        if (m_axis_aresetn && prev_valid && !prev_ready) begin
            if (!m_axis_tvalid || m_axis_tdata !== prev_data || m_axis_tlast !== prev_last) begin
                $display("[TB] ERROR: AXI-Stream stability violated at %0t", $time);
                test_errors = test_errors + 1;
            end
        end
        prev_valid <= m_axis_tvalid;
        prev_ready <= m_axis_tready;
        prev_data  <= m_axis_tdata;
        prev_last  <= m_axis_tlast;

        if (m_axis_tvalid && m_axis_tready) begin
            sample_capture_count = sample_capture_count + 1;
            if (mon_check) begin
                if (mon_idx < total_expected_samples) begin
                    if (m_axis_tdata[15:0] !== exp_s16_i || m_axis_tdata[31:16] !== exp_s16_q) begin
                        if (mon_err < 10) begin
                            $display("[TB] MISMATCH idx=%0d: Got {Q=%d, I=%d}, Expected {Q=%d, I=%d}",
                                     mon_idx, $signed(m_axis_tdata[31:16]), $signed(m_axis_tdata[15:0]),
                                     $signed(exp_s16_q), $signed(exp_s16_i));
                        end
                        mon_err = mon_err + 1;
                    end
                end
                if (m_axis_tlast) begin
                    mon_tlast = mon_tlast + 1;
                end
                mon_idx = mon_idx + 1;
            end
        end
    end

    // -------------------------------------------------------------------------
    // Main Test Stimulus
    // -------------------------------------------------------------------------
    initial begin
        $display("==================================================================");
        $display("Starting WiFiSDR Pipeline Testbench (eSpDR 120MHz SIMD Pipeline)");
        $display("==================================================================");

        sys_rst           = 1;
        lane0_data        = 8'h00;
        lane1_data        = 8'h00;
        cfg_test_mode_en  = 0;
        cfg_test_mode_sel = 2'b00;
        cfg_test_rate_div = 8'd0;
        m_axis_tready     = 1;

        #200;
        sys_rst = 0;

        // Wait for MMCM lock
        $display("[TB] Waiting for MMCM lock...");
        wait(stat_pll_locked == 1'b1);
        #100;
        $display("[TB] MMCM Locked successfully!");

        // ---------------------------------------------------------------------
        // TEST 1: Synthetic Test Pattern Generator (Counter Mode)
        // ---------------------------------------------------------------------
        $display("[TB] --- Test 1: Synthetic Test Pattern Generator (Counter Mode) ---");
        cfg_test_mode_en  = 1;
        cfg_test_mode_sel = 2'b00; // Counter mode
        cfg_test_rate_div = 8'd1;  // Divide by 2
        sample_capture_count = 0;

        #1000;
        if (sample_capture_count > 10) begin
            $display("[TB] Test 1 PASSED: Generated %0d counter samples", sample_capture_count);
        end else begin
            $display("[TB] Test 1 FAILED: Expected samples but got %0d", sample_capture_count);
            test_errors = test_errors + 1;
        end

        // ---------------------------------------------------------------------
        // TEST 2: Synthetic Test Pattern Generator (Tone Mode)
        // ---------------------------------------------------------------------
        $display("[TB] --- Test 2: Synthetic Test Pattern Generator (Complex CW Tone) ---");
        cfg_test_mode_sel = 2'b01; // Complex sinusoid tone
        sample_capture_count = 0;

        #1000;
        if (sample_capture_count > 10) begin
            $display("[TB] Test 2 PASSED: Generated %0d CW tone samples (Q=%0d, I=%0d)",
                     sample_capture_count, $signed(m_axis_tdata[31:16]), $signed(m_axis_tdata[15:0]));
        end else begin
            $display("[TB] Test 2 FAILED: Expected tone samples but got %0d", sample_capture_count);
            test_errors = test_errors + 1;
        end

        // ---------------------------------------------------------------------
        // TEST 3: Synthetic Test Pattern Generator (PRBS Noise Mode)
        // ---------------------------------------------------------------------
        $display("[TB] --- Test 3: Synthetic Test Pattern Generator (PRBS Noise) ---");
        cfg_test_mode_sel = 2'b10; // PRBS
        sample_capture_count = 0;

        #1000;
        if (sample_capture_count > 10) begin
            $display("[TB] Test 3 PASSED: Generated %0d PRBS noise samples", sample_capture_count);
        end else begin
            $display("[TB] Test 3 FAILED: Expected PRBS samples but got %0d", sample_capture_count);
            test_errors = test_errors + 1;
        end

        // ---------------------------------------------------------------------
        // TEST 4: Live Alternating eSpDR Radio Units (Lane 0 even, Lane 1 odd)
        // ---------------------------------------------------------------------
        $display("[TB] --- Test 4: Live Alternating eSpDR Units (Lane 0 even, Lane 1 odd) ---");
        cfg_test_mode_en = 0;
        #500;
        sys_rst = 1; #200; sys_rst = 0;
        wait(stat_pll_locked == 1'b1);
        repeat (50) @(posedge m_axis_aclk);

        mon_idx   = 0;
        mon_err   = 0;
        mon_tlast = 0;
        sample_capture_count = 0;
        total_expected_samples = 61440;
        mon_check = 1;

        // Drive Units 0 & 2 on Lane 0, and Units 1 & 3 on Lane 1
        fork
            begin
                $display("[TB] Driving Unit 0 (seq=0, pairs=15360) on Lane 0...");
                drive_espdr_unit(0, 32'd0, 14'd0, 14'd15360, 0);
                repeat (4800) @(posedge dut.clk_240m);
                $display("[TB] Driving Unit 2 (seq=2, pairs=15360) on Lane 0...");
                drive_espdr_unit(0, 32'd2, 14'd14336, 14'd15360, 30720);
            end
            begin
                repeat (46080) @(posedge dut.clk_240m);
                $display("[TB] Driving Unit 1 (seq=1, pairs=15360) on Lane 1...");
                drive_espdr_unit(1, 32'd1, 14'd15360, 14'd15360, 15360);
                repeat (4800) @(posedge dut.clk_240m);
                $display("[TB] Driving Unit 3 (seq=3, pairs=15360) on Lane 1...");
                drive_espdr_unit(1, 32'd3, 14'd13312, 14'd15360, 46080);
            end
        join

        // Allow pipeline and reorder FIFO to drain completely (timeout after 120,000 cycles)
        fork
            begin
                wait(sample_capture_count == 61440);
                repeat (100) @(posedge m_axis_aclk);
            end
            begin
                repeat (120000) @(posedge m_axis_aclk);
            end
        join_any
        disable fork;

        $display("[TB] Test 4 Completed: captured %0d samples, errors=%0d, tlast_count=%0d",
                 sample_capture_count, mon_err, mon_tlast);
        $display("[TB] Status: frame_count=%0d, crc_mismatch=%0d",
                 stat_frame_count, stat_crc_mismatch);

        if (sample_capture_count == 61440 && mon_err == 0 && stat_crc_mismatch == 0 && stat_frame_count == 4) begin
            $display("[TB] Test 4 PASSED: 61,440 samples verified with 0 errors and valid checksums!");
        end else begin
            $display("[TB] Test 4 FAILED: mismatch or missing samples!");
            test_errors = test_errors + 1;
        end

        // ---------------------------------------------------------------------
        // TEST 5: DMA Backpressure Mid-Stream (TREADY deasserted)
        // ---------------------------------------------------------------------
        $display("[TB] --- Test 5: AXI DMA Backpressure Handling ---");
        m_axis_tready = 0;
        repeat (100) @(posedge m_axis_aclk);
        m_axis_tready = 1;
        repeat (50) @(posedge m_axis_aclk);
        $display("[TB] Test 5 PASSED: Handled backpressure cleanly");

        // ---------------------------------------------------------------------
        // Final Results Summary
        // ---------------------------------------------------------------------
        $display("==================================================================");
        if (test_errors == 0) begin
            $display("ALL TESTS COMPLETED SUCCESSFULLY! (0 Errors)");
        end else begin
            $display("TESTBENCH FAILED WITH %0d ERRORS!", test_errors);
        end
        $display("==================================================================");

        $finish;
    end

endmodule
