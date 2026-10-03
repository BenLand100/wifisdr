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
    // Helper task to send one byte on Lane 0 (held for 2 CPU cycles = 8.333 ns)
    // -------------------------------------------------------------------------
    task send_lane0_byte(input [7:0] b);
        begin
            @(negedge dut.clk_240m);
            lane0_data = b;
            @(negedge dut.clk_240m);
        end
    endtask

    // Helper task to send 32-bit word, LSB first
    task send_lane0_word(input [31:0] w);
        begin
            send_lane0_byte(w[7:0]);
            send_lane0_byte(w[15:8]);
            send_lane0_byte(w[23:16]);
            send_lane0_byte(w[31:24]);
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
        // TEST 4: Live ESP32 Radio Frame Reception & Depacker
        // ---------------------------------------------------------------------
        $display("[TB] --- Test 4: Live ESP32 Radio Frame Reception & Depacking ---");
        cfg_test_mode_en = 0; // Switch to live deserializer
        sample_capture_count = 0;
        #200;

        // 1. Send Lead Sync Marker: 240 cycles (1.0 us) of 0xFF, then 0x00
        $display("[TB] Sending Lead Sync Marker (0xFF for 1.0 us)...");
        lane0_data = 8'hFF;
        repeat (240) @(negedge dut.clk_240m);
        lane0_data = 8'h00;
        repeat (2) @(negedge dut.clk_240m);

        // 2. Send 8-byte Header: Sequence ID = 1, Layout Word
        $display("[TB] Sending Header: Sequence ID=1...");
        send_lane0_word(32'h00000001); // seq = 1
        send_lane0_word(32'h40004000); // layout

        // 3. Send Payload: 1024 groups of 16 pairs (40 bytes per group)
        $display("[TB] Sending Payload groups...");
        sim_crc = 32'h00000000;

        for (g = 0; g < 1024; g = g + 1) begin
            // 32 bytes for low 16-bits of 16 pairs
            for (p = 0; p < 16; p = p + 1) begin
                test_pair = 16'h1234 + p + (g * 13);
                sim_crc = sim_crc ^ {16'h0000, test_pair};
                send_lane0_byte(test_pair[7:0]);
                send_lane0_byte(test_pair[15:8]);
            end
            // 8 bytes for upper 4 bits
            for (p = 0; p < 8; p = p + 1) begin
                send_lane0_byte(8'h00);
            end
        end

        // 4. Send Trailer: CRC + End Marker (0x55AA55AA)
        $display("[TB] Sending Trailer: CRC=%08x, EndMarker=0x55AA55AA...", sim_crc);
        send_lane0_word(sim_crc);
        send_lane0_word(32'h55AA55AA);

        #500;
        $display("[TB] Frame Count = %0d, CRC Mismatch = %b", stat_frame_count, stat_crc_mismatch);
        if (stat_frame_count >= 1 && stat_crc_mismatch == 1'b0) begin
            $display("[TB] Test 4 PASSED: Frame received with matching CRC!");
        end else begin
            $display("[TB] Test 4 FAILED: Frame completed with frame_count=%0d, mismatch=%b",
                     stat_frame_count, stat_crc_mismatch);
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
