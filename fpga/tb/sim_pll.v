`timescale 1ns / 1ps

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

    // 240 MHz: period = 4.1666 ns -> toggle every 2.083 ns
    always #2.083 clk_240m = ~clk_240m;
    // 80 MHz: period = 12.5000 ns -> toggle every 6.250 ns
    always #6.250 clk_120m = ~clk_120m;
    // 50 MHz:  period = 20.000 ns -> toggle every 10.000 ns
    always #10.000 clk_50m  = ~clk_50m;
endmodule
