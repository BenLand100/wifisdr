// ==============================================================================
// WiFiSDR MMCM Clock Synthesizer (20 MHz -> 240 MHz, 80 MHz, 50 MHz)
// Target: Xilinx 7-Series / Zynq-7000 (MMCME2_ADV)
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_pll #(
    parameter real CLKIN_PERIOD_NS = 50.000 // 20.000 MHz input
)(
    input  wire clk_in20m,  // 20 MHz input from ESP32-S3 GPIO 41 (MRCC pin)
    input  wire reset,      // Asynchronous active-high reset
    output wire clk_240m,   // 240 MHz sampling clock
    output wire clk_120m,   // 120 MHz processing & AXI-Stream clock
    output wire clk_50m,    // 50 MHz auxiliary / control clock
    output wire locked,     // MMCM locked output

    // Dynamic Phase Shift Interface (clocked by ps_clk)
    input  wire ps_clk,
    input  wire ps_en,
    input  wire ps_incdec,
    output wire ps_done
);

    wire clk_in_buf;
    wire clkfb_out;
    wire clkfb_buf;
    wire clk0_unbuf, clk1_unbuf, clk2_unbuf;

    // Input buffer
    IBUFG clkin_ibuf (
        .I(clk_in20m),
        .O(clk_in_buf)
    );

    // Feedback buffer
    BUFG clkfb_bufg (
        .I(clkfb_out),
        .O(clkfb_buf)
    );

    // Output clock buffers
    BUFG bufg_clk0 (
        .I(clk0_unbuf),
        .O(clk_240m)
    );

    BUFG bufg_clk1 (
        .I(clk1_unbuf),
        .O(clk_120m)
    );

    BUFG bufg_clk2 (
        .I(clk2_unbuf),
        .O(clk_50m)
    );

    // -------------------------------------------------------------------------
    // MMCM Primitive Instance:
    // VCO = 20 MHz * (60.0 / 1) = 1200 MHz (VCO range: 600 - 1200 MHz)
    // CLKOUT0 = 1200 / 5  = 240.000 MHz (with fine phase shift enabled)
    // CLKOUT1 = 1200 / 10 = 120.000 MHz
    // CLKOUT2 = 1200 / 24 =  50.000 MHz
    // -------------------------------------------------------------------------
    MMCME2_ADV #(
        .BANDWIDTH("OPTIMIZED"),
        .CLKIN1_PERIOD(CLKIN_PERIOD_NS),
        .CLKFBOUT_MULT_F(60.000),
        .DIVCLK_DIVIDE(1),
        .CLKOUT0_DIVIDE_F(5.000),     // 240 MHz
        .CLKOUT0_PHASE(0.000),
        .CLKOUT0_DUTY_CYCLE(0.500),
        .CLKOUT0_USE_FINE_PS("TRUE"), // Enable fine dynamic phase shift on 240 MHz clock
        .CLKOUT1_DIVIDE(10),          // 120 MHz (1200 / 10)
        .CLKOUT1_PHASE(0.000),
        .CLKOUT1_DUTY_CYCLE(0.500),
        .CLKOUT2_DIVIDE(24),          // 50 MHz
        .CLKOUT2_PHASE(0.000),
        .CLKOUT2_DUTY_CYCLE(0.500),
        .COMPENSATION("ZHOLD"),
        .STARTUP_WAIT("FALSE")
    ) mmcm_inst (
        .CLKIN1(clk_in_buf),
        .CLKIN2(1'b0),
        .CLKINSEL(1'b1),
        .CLKFBIN(clkfb_buf),
        .CLKFBOUT(clkfb_out),
        .CLKFBOUTB(),
        .CLKOUT0(clk0_unbuf),
        .CLKOUT0B(),
        .CLKOUT1(clk1_unbuf),
        .CLKOUT1B(),
        .CLKOUT2(clk2_unbuf),
        .CLKOUT2B(),
        .CLKOUT3(),
        .CLKOUT3B(),
        .CLKOUT4(),
        .CLKOUT5(),
        .CLKOUT6(),
        .RST(reset),
        .PWRDWN(1'b0),
        .LOCKED(locked),
        .DADDR(7'b0),
        .DCLK(1'b0),
        .DEN(1'b0),
        .DI(16'b0),
        .DO(),
        .DRDY(),
        .DWE(1'b0),
        .PSCLK(ps_clk),
        .PSEN(ps_en),
        .PSINCDEC(ps_incdec),
        .PSDONE(ps_done)
    );

endmodule
