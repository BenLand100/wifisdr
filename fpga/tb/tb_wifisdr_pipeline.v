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
    // Frame builder / bus driver. One array entry per 240 MHz cycle per lane
    // (each sample byte held for 3 cycles, exactly like transmit.S).
    // -------------------------------------------------------------------------
    localparam NSAMP  = 16384;
    localparam NCYC   = 12 + 3*NSAMP + 12;

    reg [7:0] l0cyc [0:NCYC-1];
    reg [7:0] l1cyc [0:NCYC-1];
    reg [7:0] exp_i [0:NSAMP-1];
    reg [7:0] exp_q [0:NSAMP-1];

    integer c, k;
    task build_frame(input integer f, input q_enable);
        reg [7:0] iv, qv;
        begin
            for (c = 0; c < NCYC; c = c + 1) begin
                l0cyc[c] = 8'h00;
                l1cyc[c] = 8'h00;
            end
            for (c = 0; c < 12; c = c + 1) begin
                l0cyc[c] = 8'h5A;
                l1cyc[c] = q_enable ? 8'hA5 : 8'h00;
            end
            for (k = 0; k < NSAMP; k = k + 1) begin
                iv = k[7:0] ^ f[7:0];
                qv = k[15:8] + (k[7:0] * 3) + f[7:0];
                if (k % 1000 == 3) iv = 8'h5A;     // payload that looks like a preamble
                if (k % 1000 == 7) qv = 8'hA5;
                if (k == 0) begin iv = 8'h11; qv = 8'h22; end
                exp_i[k] = iv;
                exp_q[k] = qv;
                for (c = 0; c < 3; c = c + 1) begin
                    l0cyc[12 + 3*k + c] = iv;
                    l1cyc[12 + 3*k + c] = qv;
                end
            end
            for (c = 0; c < 12; c = c + 1) begin
                l0cyc[12 + 3*NSAMP + c] = 8'hAA;
                l1cyc[12 + 3*NSAMP + c] = 8'h55;
            end
        end
    endtask

    // skew > 0 : lane 1 launches `skew` 240 MHz cycles after lane 0 (< 0: before)
    integer drv_c, s0_start, s1_start;
    task drive_frame(input integer skew);
        begin
            s0_start = (skew < 0) ? -skew : 0;
            s1_start = (skew > 0) ?  skew : 0;
            for (drv_c = 0; drv_c < NCYC + 64; drv_c = drv_c + 1) begin
                @(negedge dut.clk_240m);
                lane0_data = (drv_c >= s0_start && drv_c - s0_start < NCYC) ? l0cyc[drv_c - s0_start] : 8'h00;
                lane1_data = (drv_c >= s1_start && drv_c - s1_start < NCYC) ? l1cyc[drv_c - s1_start] : 8'h00;
            end
            lane0_data = 8'h00;
            lane1_data = 8'h00;
            repeat (600) @(negedge dut.clk_240m); // inter-frame gap
        end
    endtask

    // -------------------------------------------------------------------------
    // AXI-Stream monitor / checker
    // -------------------------------------------------------------------------
    integer test_errors = 0;
    integer sample_capture_count = 0;
    integer mon_idx = 0, mon_err = 0, mon_tlast = 0, mon_last_idx = -1;
    reg     mon_check = 0;
    reg     mon_short_ok = 0;
    integer g, p, f, skew_i;

    reg        prev_valid = 0, prev_ready = 0, prev_last = 0;
    reg [31:0] prev_data = 0;

    always @(posedge m_axis_aclk) begin
        // AXI-Stream stability rule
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
                if (m_axis_tlast && mon_short_ok && mon_idx != NSAMP - 1) begin
                    mon_last_idx = mon_idx;        // truncated packet terminator (dummy data)
                end else begin
                    if (mon_idx < NSAMP) begin
                        if (m_axis_tdata[7:0] !== exp_i[mon_idx] ||
                            m_axis_tdata[15:8] !== {8{exp_i[mon_idx][7]}} ||
                            m_axis_tdata[23:16] !== exp_q[mon_idx] ||
                            m_axis_tdata[31:24] !== {8{exp_q[mon_idx][7]}}) begin
                            if (mon_err < 5)
                                $display("[TB] MISMATCH idx=%0d got I=%h Q=%h exp I=%h Q=%h", mon_idx,
                                         m_axis_tdata[7:0], m_axis_tdata[23:16], exp_i[mon_idx], exp_q[mon_idx]);
                            mon_err = mon_err + 1;
                        end
                    end
                    if (m_axis_tlast) mon_last_idx = mon_idx;
                end
                if (m_axis_tlast) mon_tlast = mon_tlast + 1;
                mon_idx = mon_idx + 1;
                if (m_axis_tlast) mon_idx = 0;
            end
        end
    end

    task mon_start(input short_ok);
        begin
            mon_idx = 0; mon_err = 0; mon_tlast = 0; mon_last_idx = -1;
            mon_short_ok = short_ok;
            sample_capture_count = 0;
            mon_check = 1;
        end
    endtask

    task expect_frame(input [255:0] name);
        begin
            repeat (100) @(posedge m_axis_aclk);
            if (sample_capture_count == NSAMP && mon_err == 0 && mon_tlast == 1 && mon_last_idx == NSAMP - 1) begin
                $display("[TB] %0s PASSED (16384 samples, 0 mismatches, single TLAST)", name);
            end else begin
                $display("[TB] %0s FAILED: samples=%0d errs=%0d tlast=%0d last_idx=%0d",
                         name, sample_capture_count, mon_err, mon_tlast, mon_last_idx);
                test_errors = test_errors + 1;
            end
        end
    endtask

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
        // TEST 4: Live frames with various dual-core launch skews
        // ---------------------------------------------------------------------
        cfg_test_mode_en = 0;
        #500;
        sys_rst = 1; #200; sys_rst = 0;
        wait(stat_pll_locked == 1'b1);
        repeat (50) @(posedge m_axis_aclk);

        mon_check = 0;
        for (skew_i = 0; skew_i < 6; skew_i = skew_i + 1) begin
            case (skew_i)
                0: g = 0;
                1: g = 5;
                2: g = -7;
                3: g = 20;
                4: g = 1;
                default: g = -2;
            endcase
            $display("[TB] --- Test 4.%0d: live frame, lane1 skew = %0d cycles ---", skew_i, g);
            build_frame(skew_i + 1, 1);
            mon_start(0);
            drive_frame(g);
            expect_frame("Test 4");
        end
        $display("[TB] frame_count=%0d crc_mismatch=%b", stat_frame_count, stat_crc_mismatch);
        if (stat_frame_count != 6 || stat_crc_mismatch) begin
            $display("[TB] Test 4 FAILED: frame_count/crc status");
            test_errors = test_errors + 1;
        end

        // ---------------------------------------------------------------------
        // TEST 5: Lane 1 misses a frame entirely; pipeline must recover next frame
        // ---------------------------------------------------------------------
        $display("[TB] --- Test 5: lane 1 preamble lost, then recovery ---");
        build_frame(20, 0);
        mon_start(0);
        drive_frame(3);
        repeat (100) @(posedge m_axis_aclk);
        if (sample_capture_count != 0 || !stat_crc_mismatch) begin
            $display("[TB] Test 5 FAILED: expected 0 samples and error flag, got %0d (crc=%b)",
                     sample_capture_count, stat_crc_mismatch);
            test_errors = test_errors + 1;
        end else
            $display("[TB] Test 5a PASSED: unmatched frame discarded, error flagged");
        build_frame(21, 1);
        mon_start(0);
        drive_frame(4);
        expect_frame("Test 5b (recovery)");

        // ---------------------------------------------------------------------
        // TEST 6: DMA backpressure mid-frame (tready low), then recovery
        // ---------------------------------------------------------------------
        $display("[TB] --- Test 6: backpressure stall mid-frame ---");
        sys_rst = 1; #200; sys_rst = 0;
        wait(stat_pll_locked == 1'b1);
        repeat (50) @(posedge m_axis_aclk);
        build_frame(30, 1);
        mon_start(1);
        fork
            drive_frame(2);
            begin
                repeat (4000) @(negedge m_axis_aclk);
                m_axis_tready = 0;
                repeat (3000) @(negedge m_axis_aclk);
                m_axis_tready = 1;
            end
        join
        repeat (100) @(posedge m_axis_aclk);
        if (mon_tlast == 1 && sample_capture_count < NSAMP && sample_capture_count > 100 && mon_err == 0 && stat_crc_mismatch)
            $display("[TB] Test 6a PASSED: truncated packet terminated with TLAST after %0d beats, overflow flagged", sample_capture_count);
        else begin
            $display("[TB] Test 6a FAILED: tlast=%0d samples=%0d errs=%0d", mon_tlast, sample_capture_count, mon_err);
            test_errors = test_errors + 1;
        end
        build_frame(31, 1);
        mon_start(0);
        drive_frame(2);
        expect_frame("Test 6b (post-stall frame)");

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
