// ==============================================================================
// WiFiSDR Top-Level Port Stub / Wrapper
// ==============================================================================

module wifisdr_top (
    input  wire        clk_20m,
    input  wire [7:0]  lane0_data,
    input  wire [7:0]  lane1_data
);

    // Keep registers to prevent synthesis optimization during pin check
    (* DONT_TOUCH = "TRUE" *) reg [7:0] r_lane0;
    (* DONT_TOUCH = "TRUE" *) reg [7:0] r_lane1;

    always @(posedge clk_20m) begin
        r_lane0 <= lane0_data;
        r_lane1 <= lane1_data;
    end

endmodule
