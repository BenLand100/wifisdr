// Behavioural model of wifisdr_pll for simulation. 240 MHz is free-running and
// 80 MHz is divided down from it (exact 3:1 phase relationship like the MMCM).
`timescale 1ns / 1fs

module wifisdr_pll #(
    parameter real CLKIN_PERIOD_NS = 50.000
)(
    input  wire clk_in20m,
    input  wire reset,
    output reg  clk_240m,
    output reg  clk_80m,
    output reg  clk_50m,
    output reg  locked
);
    reg [1:0] div3;

    initial begin
        clk_240m = 0;
        clk_80m  = 0;
        clk_50m  = 0;
        locked   = 0;
        div3     = 0;
        #100;
        wait(!reset);
        #50;
        locked = 1;
    end

    // 240 MHz: period = 4.16667 ns
    always #2.083333 clk_240m = ~clk_240m;

    // 80 MHz: one-in-three 240 MHz cycles high (edges stay exactly 3:1 locked)
    always @(posedge clk_240m) begin
        div3    <= (div3 == 2'd2) ? 2'd0 : div3 + 1'b1;
        clk_80m <= (div3 == 2'd2);
    end

    always #10.000 clk_50m = ~clk_50m;
endmodule
