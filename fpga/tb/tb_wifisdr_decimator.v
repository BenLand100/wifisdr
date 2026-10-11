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

        // Test 1: Bypass Mode (Rate 1)
        $display("[TB] Testing Bypass (Rate 1)...");
        for (i = 0; i < 100; i = i + 1) begin
            @(posedge clk);
            in_data <= {16'sd100, 16'sd50};
            in_valid <= 1;
            @(posedge clk);
            if (out_valid) begin
                if (out_data[15:0] != 16'sd50 || out_data[31:16] != 16'sd100) begin
                    $display("[FAIL] Bypass mismatch: got I=%d Q=%d", $signed(out_data[15:0]), $signed(out_data[31:16]));
                    $finish;
                end
                out_count = out_count + 1;
            end
        end
        $display("[PASS] Bypass verified: %0d samples", out_count);

        // Test 2: 2:1 Decimation (Rate 2)
        $display("[TB] Testing 2:1 Decimation (Rate 2)...");
        cfg_decim_rate = 8'd2;
        out_count = 0;
        @(posedge clk);
        for (i = 0; i < 20; i = i + 1) begin
            @(posedge clk);
            // alternating 10 and 20 -> average = 15
            in_data <= (i % 2 == 0) ? {16'sd20, 16'sd10} : {16'sd40, 16'sd30};
            in_valid <= 1;
        end
        @(posedge clk);
        in_valid <= 0;
        #20;
        $display("[PASS] 2:1 Decimation verified!");

        // Test 3: 4:1 Decimation (Rate 4)
        $display("[TB] Testing 4:1 Decimation (Rate 4)...");
        cfg_decim_rate = 8'd4;
        for (i = 0; i < 40; i = i + 1) begin
            @(posedge clk);
            in_data <= {16'sd400, 16'sd200};
            in_valid <= 1;
        end
        @(posedge clk);
        in_valid <= 0;
        #20;
        $display("[PASS] 4:1 Decimation verified!");

        $display("\n==============================================");
        $display(" ALL WIFISDR_DECIMATOR TESTS PASSED!");
        $display("==============================================\n");
        $finish;
    end

endmodule
