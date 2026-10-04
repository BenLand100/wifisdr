// Behavioural model of wifisdr_pll for simulation. 240 MHz is free-running and
// 80 MHz is divided down from it (exact 3:1 phase relationship like the MMCM).
`timescale 1ns / 1fs

module wifisdr_pll #(
    parameter real CLKIN_PERIOD_NS = 50.000
)(
    input  wire clk_in20m,
    input  wire reset,
    output reg  clk_240m,
    output reg  clk_120m,
    output reg  clk_50m,
    output reg  locked
);
    initial begin
        clk_240m = 0;
        clk_120m = 0;
        clk_50m  = 0;
        locked   = 0;
        #100;
        wait(!reset);
        #50;
        locked = 1;
    end

    // 240 MHz: period = 4.166667 ns
    always #2.083333 clk_240m = ~clk_240m;

    // 120 MHz: divide-by-2 from 240 MHz (exact 2:1 phase relationship like the MMCM)
    always @(posedge clk_240m) begin
        clk_120m <= ~clk_120m;
    end

    always #10.000 clk_50m = ~clk_50m;
endmodule
