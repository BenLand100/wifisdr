// ==============================================================================
// WiFiSDR Pipeline Self-Checking Testbench
// Validates Deserializer, Depacker, Test Pattern Generator & AXI-Stream interface
// ==============================================================================

`timescale 1ns / 1ps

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
        .sys_rst           (sys_rst),
        .cfg_test_mode_en  (cfg_test_mode_en),
        .cfg_test_mode_sel (cfg_test_mode_sel),
        .cfg_test_rate_div (cfg_test_rate_div),
        .stat_pll_locked   (stat_pll_locked),
        .stat_frame_count  (stat_frame_count),
        .stat_current_seq  (stat_current_seq),
        .stat_crc_mismatch (stat_crc_mismatch),
        .stat_frame_active (stat_frame_active),
        .m_axis_aclk       (m_axis_aclk),
        .m_axis_aresetn    (m_axis_aresetn),
        .m_axis_tdata      (m_axis_tdata),
        .m_axis_tkeep      (m_axis_tkeep),
        .m_axis_tvalid     (m_axis_tvalid),
        .m_axis_tready     (m_axis_tready),
        .m_axis_tlast      (m_axis_tlast)
    );

    // -------------------------------------------------------------------------
    // Helper task to send one 16-bit sample (held for 3 CPU cycles = 12.500 ns @ 80 MSPS)
    // -------------------------------------------------------------------------
    task send_bus_sample(input [7:0] i_val, input [7:0] q_val);
        begin
            @(negedge dut.clk_240m);
            lane0_data = i_val;
            lane1_data = q_val;
            @(negedge dut.clk_240m);
            @(negedge dut.clk_240m);
        end
    endtask

    integer test_errors = 0;
    integer sample_capture_count = 0;
    integer g, p;
    reg [31:0] sim_crc;
    reg [15:0] test_pair;

    // Monitor AXI-Stream output
    always @(posedge m_axis_aclk) begin
        if (m_axis_tvalid && m_axis_tready) begin
            sample_capture_count = sample_capture_count + 1;
        end
    end

    // -------------------------------------------------------------------------
    // Main Test Stimulus
    // -------------------------------------------------------------------------
    initial begin
        $display("==================================================================");
        $display("Starting WiFiSDR Pipeline Testbench");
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
        // TEST 4: Live ESP32 Radio Frame Reception & Depacker (Option A)
        // ---------------------------------------------------------------------
        $display("[TB] --- Test 4: Option A Direct Symmetrical Frame Reception ---");
        cfg_test_mode_en = 0; // Switch to live deserializer
        sample_capture_count = 0;
        #200;

        // 1. Send Preamble: 0xA55A for 4 samples (12 cycles of 240 MHz)
        $display("[TB] Sending 16-bit Preamble (0xA55A)...");
        lane0_data = 8'h5A;
        lane1_data = 8'hA5;
        repeat (12) @(negedge dut.clk_240m);

        // 2. Send 16,384 monotonic samples
        $display("[TB] Sending 16,384 monotonic samples...");
        for (g = 0; g < 16384; g = g + 1) begin
            send_bus_sample(g[7:0], g[15:8]);
        end

        // 3. Send Trailer: 0x55AA for 4 samples (12 cycles of 240 MHz)
        $display("[TB] Sending Trailer (0x55AA)...");
        lane0_data = 8'hAA;
        lane1_data = 8'h55;
        repeat (12) @(negedge dut.clk_240m);
        lane0_data = 8'h00;
        lane1_data = 8'h00;

        #500;
        $display("[TB] Frame Count = %0d, Captured Samples = %0d", stat_frame_count, sample_capture_count);
        if (stat_frame_count >= 1 && sample_capture_count == 16384) begin
            $display("[TB] Test 4 PASSED: Exactly 16,384 samples received with 0 dropped words!");
        end else begin
            $display("[TB] Test 4 FAILED: Expected 16384 samples, got %0d (frame_count=%0d)",
                     sample_capture_count, stat_frame_count);
            test_errors = test_errors + 1;
        end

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
