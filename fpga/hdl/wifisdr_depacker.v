// ==============================================================================
// WiFiSDR Frame Depacker
// Maps paired 8-bit I/Q (from the deserializer) to sign-extended 16-bit IQ,
// tracks frames (16,384 samples) and flags TLAST on the final sample.
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_depacker #(
    parameter [15:0] SAMPLES_PER_FRAME = 16'd16384
)(
    input  wire        clk_80m,
    input  wire        reset,

    // Paired sample stream from deserializer
    input  wire [7:0]  in_i,
    input  wire [7:0]  in_q,
    input  wire        in_valid,
    input  wire        in_sync,        // first sample of a frame
    input  wire        in_lane_error,  // lane desync / overflow pulse

    // Output sample stream (synchronous to clk_80m, no backpressure)
    output reg  [15:0] sample_i,
    output reg  [15:0] sample_q,
    output reg         sample_valid,
    output reg         sample_last,

    // Status / Integrity registers
    output reg  [31:0] current_seq,
    output reg  [31:0] frame_count,
    output reg         crc_mismatch,   // sticky: lane error or truncated frame seen
    output reg         frame_active
);

    reg [15:0] sample_cnt;   // samples already emitted in the current frame

    always @(posedge clk_80m) begin
        if (reset) begin
            sample_i     <= 16'd0;
            sample_q     <= 16'd0;
            sample_valid <= 1'b0;
            sample_last  <= 1'b0;
            current_seq  <= 32'd0;
            frame_count  <= 32'd0;
            crc_mismatch <= 1'b0;
            frame_active <= 1'b0;
            sample_cnt   <= 16'd0;
        end else begin
            sample_valid <= 1'b0;
            sample_last  <= 1'b0;

            if (in_lane_error)
                crc_mismatch <= 1'b1;

            if (in_valid && in_sync) begin
                // A new frame starting while one is active means the old one was truncated
                if (frame_active)
                    crc_mismatch <= 1'b1;
                frame_active <= 1'b1;
                sample_cnt   <= 16'd1;
                current_seq  <= current_seq + 1'b1;
                sample_i     <= {{8{in_i[7]}}, in_i};
                sample_q     <= {{8{in_q[7]}}, in_q};
                sample_valid <= 1'b1;
            end else if (in_valid && frame_active) begin
                sample_i     <= {{8{in_i[7]}}, in_i};
                sample_q     <= {{8{in_q[7]}}, in_q};
                sample_valid <= 1'b1;
                if (sample_cnt == SAMPLES_PER_FRAME - 1'b1) begin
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
