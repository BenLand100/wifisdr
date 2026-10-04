// ==============================================================================
// WiFiSDR Single-Lane Receiver (240 MHz domain)
//
// One instance per 8-bit lane (Lane 0 = I / ESP32 Core 0, Lane 1 = Q / Core 1).
// Each lane finds its own preamble, so the (few-cycle) software launch skew
// between the two ESP32 cores never matters here.
//
// Bus format per lane (each byte held for exactly 3 cycles of 240 MHz):
//   PREAMBLE_BYTE x4 (12 cycles) | 16,384 sample bytes | trailer x4 | idle
//
// Output interface: a registered {byte, sync} that changes only once per
// 3 cycles, with `out_valid` high for exactly 3*N cycles for N samples. The
// consumer runs on the phase-locked 80 MHz clock (3:1 from the same MMCM), so
// every 80 MHz edge lands on exactly one stable sample. `out_sync` marks the
// first sample of a frame.
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_lane_rx #(
    parameter [7:0] PREAMBLE_BYTE = 8'h5A,
    parameter [15:0] SAMPLES_PER_FRAME = 16'd16384
)(
    input  wire       clk_240m,
    input  wire       reset,
    input  wire [7:0] pins,

    output reg  [7:0] out_byte,
    output reg        out_sync,
    output reg        out_valid
);

    localparam ST_IDLE    = 2'd0;
    localparam ST_PAYLOAD = 2'd1;
    localparam ST_TRAILER = 2'd2;

    // Two-flop input synchronizer (bus is source-synchronous to an unrelated phase)
    (* ASYNC_REG = "TRUE" *) reg [7:0] r_sync0, r_sync1;
    always @(posedge clk_240m) begin
        r_sync0 <= pins;
        r_sync1 <= r_sync0;
    end

    reg [1:0]  state;
    reg [1:0]  phase;      // cycle index (0..2) within the current 3-cycle sample
    reg [3:0]  pre_cnt;    // consecutive cycles matching the preamble byte (saturating)
    reg [15:0] sample_cnt;
    reg [4:0]  trail_cnt;
    reg        first_pending;
    reg [1:0]  hold;       // keeps out_valid high for 3 cycles after the last capture

    always @(posedge clk_240m) begin
        if (reset) begin
            state         <= ST_IDLE;
            phase         <= 2'd0;
            pre_cnt       <= 4'd0;
            sample_cnt    <= 16'd0;
            trail_cnt     <= 5'd0;
            first_pending <= 1'b0;
            hold          <= 2'd0;
            out_byte      <= 8'd0;
            out_sync      <= 1'b0;
            out_valid     <= 1'b0;
        end else begin
            // Default: let out_valid decay 3 cycles after the last capture
            if (hold != 2'd0)
                hold <= hold - 1'b1;
            else
                out_valid <= 1'b0;

            case (state)
                ST_IDLE: begin
                    if (r_sync1 == PREAMBLE_BYTE) begin
                        if (pre_cnt != 4'd15)
                            pre_cnt <= pre_cnt + 1'b1;
                    end else begin
                        pre_cnt <= 4'd0;
                        // A genuine preamble is 12 cycles (tolerate 1-2 cycles of
                        // edge skew). A longer run means sample 0 equals the preamble
                        // byte, so lock cannot be trusted: skip this frame instead.
                        if (pre_cnt >= 4'd9 && pre_cnt <= 4'd13) begin
                            // This cycle is cycle 0 of sample 0; next cycle (center) is 1.
                            phase         <= 2'd1;
                            sample_cnt    <= 16'd0;
                            first_pending <= 1'b1;
                            state         <= ST_PAYLOAD;
                        end
                    end
                end

                ST_PAYLOAD: begin
                    phase <= (phase == 2'd2) ? 2'd0 : phase + 1'b1;
                    if (phase == 2'd1) begin
                        // Center of the 3-cycle sample window
                        out_byte      <= r_sync1;
                        out_sync      <= first_pending;
                        out_valid     <= 1'b1;
                        hold          <= 2'd2;
                        first_pending <= 1'b0;
                        if (sample_cnt == SAMPLES_PER_FRAME - 1'b1) begin
                            state     <= ST_TRAILER;
                            trail_cnt <= 5'd0;
                        end else begin
                            sample_cnt <= sample_cnt + 1'b1;
                        end
                    end
                end

                ST_TRAILER: begin
                    // Skip trailer (12 cycles) + remainder of the last sample
                    if (trail_cnt == 5'd16) begin
                        state   <= ST_IDLE;
                        pre_cnt <= 4'd0;
                    end else begin
                        trail_cnt <= trail_cnt + 1'b1;
                    end
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

endmodule
