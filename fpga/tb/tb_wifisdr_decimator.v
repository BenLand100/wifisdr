`timescale 1ns / 1ps

module tb_wifisdr_decimator;

    reg clk;
    reg reset;
    reg [31:0] in_data;
    reg in_valid;
    reg [7:0] cfg_decim_rate;

    wire [31:0] out_data;
    wire out_valid;
    wire out_last;

    wifisdr_decimator dut (
        .clk(clk),
        .reset(reset),
        .in_data(in_data),
        .in_valid(in_valid),
        .cfg_decim_rate(cfg_decim_rate),
        .out_data(out_data),
        .out_valid(out_valid),
        .out_last(out_last)
    );

    always #4.167 clk = ~clk; // 120 MHz

    integer i;
    integer out_count;
    integer expected_out;
    reg signed [15:0] out_i, out_q;

    task test_rate(input [7:0] rate, input integer num_inputs, input signed [15:0] val_i, input signed [15:0] val_q);
        integer k;
        begin
            $display("[TB] Testing Rate %0d (%0d:1 Decimation)...", rate, (rate <= 1) ? 1 : rate);
            cfg_decim_rate = rate;
            out_count = 0;
            @(posedge clk);
            for (k = 0; k < num_inputs; k = k + 1) begin
                @(posedge clk);
                in_data <= {val_q, val_i};
                in_valid <= 1;
                @(negedge clk);
                if (out_valid) begin
                    out_i = out_data[15:0];
                    out_q = out_data[31:16];
                    if ((out_i < val_i - 2) || (out_i > val_i + 2) ||
                        (out_q < val_q - 2) || (out_q > val_q + 2)) begin
                        $display("[FAIL] Rate %0d mismatch: expected (%0d, %0d), got (%0d, %0d)",
                                 rate, val_i, val_q, out_i, out_q);
                        $finish;
                    end
                    out_count = out_count + 1;
                end
            end
            @(posedge clk);
            in_valid <= 0;
            @(negedge clk);
            if (out_valid) begin
                out_i = out_data[15:0];
                out_q = out_data[31:16];
                if ((out_i < val_i - 2) || (out_i > val_i + 2) ||
                    (out_q < val_q - 2) || (out_q > val_q + 2)) begin
                    $display("[FAIL] Rate %0d mismatch: expected (%0d, %0d), got (%0d, %0d)",
                             rate, val_i, val_q, out_i, out_q);
                    $finish;
                end
                out_count = out_count + 1;
            end
            #20;
            expected_out = (rate <= 1) ? num_inputs : (num_inputs / rate);
            if (out_count != expected_out) begin
                $display("[FAIL] Rate %0d sample count mismatch: expected %0d, got %0d",
                         rate, expected_out, out_count);
                $finish;
            end
            $display("[PASS] Rate %0d verified: %0d output samples", rate, out_count);
        end
    endtask

    initial begin
        clk = 0;
        reset = 1;
        in_data = 0;
        in_valid = 0;
        cfg_decim_rate = 8'd1; // Bypass
        out_count = 0;

        #50;
        reset = 0;
        #20;

        // Test 1: Bypass (Rate 1) - 60 MSPS
        test_rate(8'd1, 60, 16'sd100, -16'sd200);

        // Test 2: 2:1 Decimation (Rate 2) - 30 MSPS
        test_rate(8'd2, 60, 16'sd500, 16'sd1000);

        // Test 3: 3:1 Decimation (Rate 3) - 20 MSPS
        test_rate(8'd3, 60, 16'sd1200, -16'sd600);

        // Test 4: 4:1 Decimation (Rate 4) - 15 MSPS
        test_rate(8'd4, 60, -16'sd800, 16'sd400);

        // Test 5: 6:1 Decimation (Rate 6) - 10 MSPS
        test_rate(8'd6, 60, 16'sd3000, -16'sd1500);

        // Test 6: 12:1 Decimation (Rate 12) - 5 MSPS
        test_rate(8'd12, 120, -16'sd2500, 16'sd5000);

        // Test 7: 24:1 Decimation (Rate 24) - 2.5 MSPS
        test_rate(8'd24, 240, 16'sd4000, -16'sd2000);

        // Test 8: 30:1 Decimation (Rate 30) - 2.0 MSPS
        test_rate(8'd30, 300, 16'sd1500, 16'sd3500);

        // Test 9: 60:1 Decimation (Rate 60) - 1.0 MSPS
        test_rate(8'd60, 600, -16'sd6000, 16'sd1000);

        // Test 10: 64:1 Decimation (Rate 64)
        test_rate(8'd64, 640, 16'sd10000, -16'sd10000);

        $display("\n==============================================");
        $display(" ALL WIFISDR_DECIMATOR TESTS PASSED!");
        $display("==============================================\n");
        $finish;
    end

endmodule
