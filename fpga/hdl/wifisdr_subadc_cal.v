// ==============================================================================
// WiFiSDR 16-Phase Time-Interleaved Sub-ADC DC Offset Calibration Engine
//
// The ESP32-S3 Wi-Fi baseband ADC is an uncalibrated 16-phase time-interleaved
// ADC (TI-ADC). In raw baseband dump mode, each sub-ADC channel has an independent
// manufacturing DC offset mismatch.
//
// At 60 MSPS, the 16 sub-ADC offsets repeat periodically every 16 samples, creating
// discrete spectral comb spurs at harmonics of 60 MHz / 16 = 3.75 MHz. When decimated
// downstream (e.g. by M=24 to 2.5 MSPS), these offsets alias into prominent tones
// at ±625 kHz (fs/4), ±937.5 kHz (3fs/8), and ±1.25 MHz (fs/2 Nyquist).
//
// This module tracks and subtracts the independent DC offset of each of the 16
// sub-ADC phases in real-time BEFORE decimation, using 16 parallel Q16.16 fixed-point
// Exponential Moving Average (EMA) accumulators:
//
//   dc_val[m] = round(acc[m] >> 16)
//   y[n]      = x[n] - dc_val[m]
//   acc[m]   <= acc[m] + round((x[n] << 16) - acc[m]) >>> SHIFT
//
// Pipelined in 2 clock stages to guarantee timing closure at 120 MHz (WNS > +2 ns).
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_subadc_cal (
    input  wire               clk,          // 120 MHz pipeline clock
    input  wire               reset,        // Synchronous active-high reset
    input  wire               enable,       // 1 = Calibrate & subtract, 0 = Bypass
    input  wire [3:0]         cfg_shift,    // EMA shift factor (default 9 if 0)
    input  wire               clear_acc,    // Pulse to clear all accumulators

    // Sample Input (from reorder engine, paced at 60/80 MSPS)
    input  wire signed [15:0] in_i,
    input  wire signed [15:0] in_q,
    input  wire [3:0]         in_phase,     // Sub-ADC phase index [0..15]
    input  wire               in_valid,
    input  wire               in_last,

    // Sample Output (calibrated, 2 cycle latency)
    output reg  signed [15:0] out_i = 16'sd0,
    output reg  signed [15:0] out_q = 16'sd0,
    output reg  [3:0]         out_phase = 4'd0,
    output reg                out_valid = 1'b0,
    output reg                out_last = 1'b0
);

    // Effective shift factor: default to 9 if cfg_shift is 0
    wire [3:0] eff_shift = (cfg_shift == 4'd0) ? 4'd9 : cfg_shift;
    wire signed [31:0] round_offset = 32'sd1 <<< (eff_shift - 1);

    // 16-phase Q16.16 DC accumulators (32-bit signed per phase)
    reg signed [31:0] acc_i [0:15];
    reg signed [31:0] acc_q [0:15];

    integer idx;
    initial begin
        for (idx = 0; idx < 16; idx = idx + 1) begin
            acc_i[idx] = 32'sd0;
            acc_q[idx] = 32'sd0;
        end
    end

    // =========================================================================
    // Pipeline Stage 1: Read Accumulators for current phase
    // =========================================================================
    reg signed [15:0] stg1_in_i = 16'sd0;
    reg signed [15:0] stg1_in_q = 16'sd0;
    reg [3:0]         stg1_phase = 4'd0;
    reg               stg1_valid = 1'b0;
    reg               stg1_last = 1'b0;
    reg signed [31:0] stg1_acc_i = 32'sd0;
    reg signed [31:0] stg1_acc_q = 32'sd0;

    always @(posedge clk) begin
        if (reset) begin
            stg1_in_i  <= 16'sd0;
            stg1_in_q  <= 16'sd0;
            stg1_phase <= 4'd0;
            stg1_valid <= 1'b0;
            stg1_last  <= 1'b0;
            stg1_acc_i <= 32'sd0;
            stg1_acc_q <= 32'sd0;
        end else begin
            stg1_in_i  <= in_i;
            stg1_in_q  <= in_q;
            stg1_phase <= in_phase;
            stg1_valid <= in_valid;
            stg1_last  <= in_last;
            stg1_acc_i <= acc_i[in_phase];
            stg1_acc_q <= acc_q[in_phase];
        end
    end

    // =========================================================================
    // Pipeline Stage 2: Arithmetic (Subtract DC, Compute Error, Update Acc)
    // =========================================================================
    // Symmetric round to 16-bit integer DC offset value
    wire signed [15:0] dc_val_i = (stg1_acc_i + 32'sd32768) >>> 16;
    wire signed [15:0] dc_val_q = (stg1_acc_q + 32'sd32768) >>> 16;

    // Calibrated sample
    wire signed [16:0] diff_i = stg1_in_i - dc_val_i;
    wire signed [16:0] diff_q = stg1_in_q - dc_val_q;

    // Saturated 16-bit output
    wire signed [15:0] sat_i = (diff_i > 17'sd32767) ? 16'sd32767 :
                               ((diff_i < -17'sd32768) ? -16'sd32768 : diff_i[15:0]);
    wire signed [15:0] sat_q = (diff_q > 17'sd32767) ? 16'sd32767 :
                               ((diff_q < -17'sd32768) ? -16'sd32768 : diff_q[15:0]);

    // Tracking error and accumulator update with symmetric rounding
    wire signed [31:0] in_scaled_i = {stg1_in_i, 16'h0000};
    wire signed [31:0] in_scaled_q = {stg1_in_q, 16'h0000};
    wire signed [31:0] err_i = in_scaled_i - stg1_acc_i;
    wire signed [31:0] err_q = in_scaled_q - stg1_acc_q;

    wire signed [31:0] next_acc_i = stg1_acc_i + ((err_i + round_offset) >>> eff_shift);
    wire signed [31:0] next_acc_q = stg1_acc_q + ((err_q + round_offset) >>> eff_shift);

    always @(posedge clk) begin
        if (reset || clear_acc) begin
            for (idx = 0; idx < 16; idx = idx + 1) begin
                acc_i[idx] <= 32'sd0;
                acc_q[idx] <= 32'sd0;
            end
            out_i     <= 16'sd0;
            out_q     <= 16'sd0;
            out_phase <= 4'd0;
            out_valid <= 1'b0;
            out_last  <= 1'b0;
        end else begin
            out_valid <= stg1_valid;
            out_last  <= stg1_last;
            out_phase <= stg1_phase;

            if (stg1_valid) begin
                if (enable) begin
                    out_i <= sat_i;
                    out_q <= sat_q;
                    acc_i[stg1_phase] <= next_acc_i;
                    acc_q[stg1_phase] <= next_acc_q;
                end else begin
                    // Bypass mode: output raw input
                    out_i <= stg1_in_i;
                    out_q <= stg1_in_q;
                end
            end
        end
    end

endmodule
