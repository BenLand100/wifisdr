`timescale 1ns / 1ps

module tb_wifisdr_subadc_cal;

    reg clk;
    reg reset;
    reg enable;
    reg [3:0] cfg_shift;
    reg clear_acc;

    reg signed [15:0] in_i;
    reg signed [15:0] in_q;
    reg [3:0] in_phase;
    reg in_valid;
    reg in_last;

    wire signed [15:0] out_i;
    wire signed [15:0] out_q;
    wire [3:0] out_phase;
    wire out_valid;
    wire out_last;

    wifisdr_subadc_cal dut (
        .clk(clk),
        .reset(reset),
        .enable(enable),
        .cfg_shift(cfg_shift),
        .clear_acc(clear_acc),
        .in_i(in_i),
        .in_q(in_q),
        .in_phase(in_phase),
        .in_valid(in_valid),
        .in_last(in_last),
        .out_i(out_i),
        .out_q(out_q),
        .out_phase(out_phase),
        .out_valid(out_valid),
        .out_last(out_last)
    );

    always #4.167 clk = ~clk; // 120 MHz

    // Ground truth offsets for the 16 sub-ADCs (representative of ESP32-S3 hardware)
    reg signed [15:0] offset_i [0:15];
    reg signed [15:0] offset_q [0:15];

    integer k, p;
    reg signed [15:0] last_out_i [0:15];
    reg signed [15:0] last_out_q [0:15];

    initial begin
        // Set realistic sub-ADC DC offsets observed on hardware
        offset_i[0]  =  16'sd65;  offset_q[0]  = -16'sd42;
        offset_i[1]  = -16'sd48;  offset_q[1]  =  16'sd55;
        offset_i[2]  = -16'sd55;  offset_q[2]  =  16'sd20;
        offset_i[3]  =  16'sd18;  offset_q[3]  = -16'sd75;
        offset_i[4]  =  16'sd67;  offset_q[4]  = -16'sd38;
        offset_i[5]  = -16'sd48;  offset_q[5]  =  16'sd62;
        offset_i[6]  = -16'sd55;  offset_q[6]  =  16'sd15;
        offset_i[7]  =  16'sd25;  offset_q[7]  = -16'sd80;
        offset_i[8]  =  16'sd60;  offset_q[8]  = -16'sd40;
        offset_i[9]  = -16'sd50;  offset_q[9]  =  16'sd58;
        offset_i[10] = -16'sd52;  offset_q[10] =  16'sd18;
        offset_i[11] =  16'sd22;  offset_q[11] = -16'sd72;
        offset_i[12] =  16'sd63;  offset_q[12] = -16'sd35;
        offset_i[13] = -16'sd45;  offset_q[13] =  16'sd65;
        offset_i[14] = -16'sd58;  offset_q[14] =  16'sd12;
        offset_i[15] =  16'sd20;  offset_q[15] = -16'sd85;

        clk = 0;
        reset = 1;
        enable = 1;
        cfg_shift = 4'd8; // Shift 8 (256 samples per sub-ADC for rapid test convergence)
        clear_acc = 0;
        in_i = 0;
        in_q = 0;
        in_phase = 0;
        in_valid = 0;
        in_last = 0;

        #50;
        reset = 0;
        #20;

        $display("=== [TB] Testing Sub-ADC Calibration Engine ===");
        $display("[*] Feeding 32,768 samples with 16 distinct sub-ADC DC offsets...");

        for (k = 0; k < 32768; k = k + 1) begin
            @(posedge clk);
            in_phase <= k[3:0];
            in_i <= offset_i[k % 16];
            in_q <= offset_q[k % 16];
            in_valid <= 1;
            in_last <= (k == 32767);

            @(negedge clk);
            if (out_valid && k >= 32768 - 16) begin
                last_out_i[out_phase] = out_i;
                last_out_q[out_phase] = out_q;
            end
        end

        // Clock out the very last pipeline stage
        @(posedge clk);
        in_valid <= 0;
        in_last <= 0;
        @(negedge clk);
        if (out_valid) begin
            last_out_i[out_phase] = out_i;
            last_out_q[out_phase] = out_q;
        end
        #50;

        $display("\n=== [TB] Settled Sub-ADC Output Values (Expected 0) ===");
        for (p = 0; p < 16; p = p + 1) begin
            $display("  Sub-ADC %2d: In_I=%+4d, Out_I=%+2d | In_Q=%+4d, Out_Q=%+2d",
                     p, offset_i[p], last_out_i[p],
                     offset_q[p], last_out_q[p]);
            if (last_out_i[p] < -1 || last_out_i[p] > 1 ||
                last_out_q[p] < -1 || last_out_q[p] > 1) begin
                $display("[FAIL] Sub-ADC %0d offset did not converge to 0!", p);
                $finish;
            end
        end

        // Test Bypass Mode
        $display("\n[*] Testing Bypass Mode (enable = 0)...");
        enable = 0;
        @(posedge clk);
        in_phase <= 4'd3;
        in_i <= 16'sd1234;
        in_q <= -16'sd4321;
        in_valid <= 1;
        @(posedge clk);
        in_valid <= 0;
        @(posedge clk);
        @(negedge clk);
        if (out_i != 16'sd1234 || out_q != -16'sd4321) begin
            $display("[FAIL] Bypass mode failed: got (%0d, %0d), expected (1234, -4321)", out_i, out_q);
            $finish;
        end
        $display("[PASS] Bypass mode verified!");

        $display("\n=== [TB] All Sub-ADC Calibration Tests Passed Successfully! ===");
        $finish;
    end

endmodule
