// ==============================================================================
// WiFiSDR Direct Symmetrical IQ Depacker & Frame Engine (Option A)
// Directly maps Lane 0 (I) and Lane 1 (Q) into standard 16-bit signed IQ samples
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_depacker (
    input  wire        clk_120m,
    input  wire        reset,

    // Stream from Deserializer
    input  wire [7:0]  lane0_byte,     // In-phase sample (Core 0 / Lane 0)
    input  wire [7:0]  lane1_byte,     // Quadrature sample (Core 1 / Lane 1)
    input  wire        lane0_valid,
    input  wire        lane0_sync,

    // Output sample stream (synchronous to clk_120m)
    output reg  [15:0] sample_i,
    output reg  [15:0] sample_q,
    output reg         sample_valid,
    output reg         sample_last,

    // Status / Integrity registers
    output reg  [31:0] current_seq,
    output reg  [31:0] frame_count,
    output reg         crc_mismatch,
    output reg         frame_active
);

    reg [15:0] sample_cnt;

    always @(posedge clk_120m or posedge reset) begin
        if (reset) begin
            sample_i      <= 16'd0;
            sample_q      <= 16'd0;
            sample_valid  <= 1'b0;
            sample_last   <= 1'b0;
            current_seq   <= 32'd0;
            frame_count   <= 32'd0;
            crc_mismatch  <= 1'b0;
            frame_active  <= 1'b0;
            sample_cnt    <= 16'd0;
        end else begin
            sample_valid <= 1'b0;
            sample_last  <= 1'b0;

            if (lane0_sync) begin
                frame_active <= 1'b1;
                sample_cnt   <= 16'd0;
                current_seq  <= current_seq + 1'b1;
            end else if (lane0_valid && frame_active) begin
                // Sign extend 8-bit to 16-bit two's complement
                sample_i     <= {{8{lane0_byte[7]}}, lane0_byte};
                sample_q     <= {{8{lane1_byte[7]}}, lane1_byte};
                sample_valid <= 1'b1;

                if (sample_cnt == 16'd16383) begin
                    sample_last  <= 1'b1;
                    frame_active <= 1'b0;
                    frame_count  <= frame_count + 1'b1;
                    sample_cnt   <= 16'd0;
                end else begin
                    sample_cnt <= sample_cnt + 1'b1;
                end
            end
        end
    end

endmodule
