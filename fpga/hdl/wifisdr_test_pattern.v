// ==============================================================================
// WiFiSDR On-Demand Synthetic Test Pattern Generator (For PL/DMA/Host Debugging)
// Generates:
//   - Mode 0 (2'b00): Monotonic Ramp/Counter (Verifies exact sample integrity)
//   - Mode 1 (2'b01): Complex Quadrature Tone / CW (Verifies SDR++ FFT & Waterfall)
//   - Mode 2 (2'b10): PRBS / Wideband Pseudo-Random Noise
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_test_pattern (
    input  wire        clk,            // Processing clock (120 MHz)
    input  wire        reset,          // Active-high reset
    input  wire        enable,         // Test pattern enable
    input  wire [1:0]  mode,           // 00=Counter, 01=Complex Tone, 10=PRBS
    input  wire [7:0]  rate_div,       // Clock divider (0 = continuous full rate)

    // Output sample stream
    output reg  [15:0] pattern_i,
    output reg  [15:0] pattern_q,
    output reg         pattern_valid,
    output reg         pattern_last
);

    reg [7:0]  r_div_cnt;
    wire       sample_tick = (r_div_cnt == rate_div);

    // Rate divider
    always @(posedge clk or posedge reset) begin
        if (reset) begin
            r_div_cnt <= 8'd0;
        end else if (enable) begin
            if (sample_tick)
                r_div_cnt <= 8'd0;
            else
                r_div_cnt <= r_div_cnt + 1'b1;
        end else begin
            r_div_cnt <= 8'd0;
        end
    end

    // -------------------------------------------------------------------------
    // Mode 0: Monotonic Ramp Counter
    // -------------------------------------------------------------------------
    reg [15:0] r_counter_i;
    reg [15:0] r_counter_q;
    reg [13:0] r_frame_sample_cnt;

    // -------------------------------------------------------------------------
    // Mode 1: Quadrature NCO / DDS Tone Generator (64-entry Sine/Cosine Table)
    // -------------------------------------------------------------------------
    reg [5:0]  r_phase;
    reg [15:0] lut_sin [0:63];
    reg [15:0] lut_cos [0:63];

    // Initialize 64-point quarter-wave sinusoid table
    integer n;
    real angle, s_val, c_val;
    initial begin
        for (n = 0; n < 64; n = n + 1) begin
            // 16-bit signed amplitude: +/- 24000
            lut_sin[n] = $rtoi(24000.0 * $sin(2.0 * 3.141592653589793 * n / 64.0));
            lut_cos[n] = $rtoi(24000.0 * $cos(2.0 * 3.141592653589793 * n / 64.0));
        end
    end

    // -------------------------------------------------------------------------
    // Mode 2: 16-bit PRBS / Galois LFSR
    // -------------------------------------------------------------------------
    reg [15:0] r_lfsr_i;
    reg [15:0] r_lfsr_q;

    // Output Generation
    always @(posedge clk or posedge reset) begin
        if (reset) begin
            pattern_i          <= 16'd0;
            pattern_q          <= 16'd0;
            pattern_valid      <= 1'b0;
            pattern_last       <= 1'b0;
            r_counter_i        <= 16'd0;
            r_counter_q        <= 16'd0;
            r_phase            <= 6'd0;
            r_lfsr_i           <= 16'hACE1;
            r_lfsr_q           <= 16'h1337;
            r_frame_sample_cnt <= 14'd0;
        end else if (enable && sample_tick) begin
            pattern_valid <= 1'b1;

            // Frame counter (mark last every 16,384 samples like real frames)
            if (r_frame_sample_cnt == 14'd16383) begin
                r_frame_sample_cnt <= 14'd0;
                pattern_last       <= 1'b1;
            end else begin
                r_frame_sample_cnt <= r_frame_sample_cnt + 1'b1;
                pattern_last       <= 1'b0;
            end

            case (mode)
                2'b00: begin
                    // Counter Mode: I counts up, Q counts down
                    pattern_i   <= r_counter_i;
                    pattern_q   <= r_counter_q;
                    r_counter_i <= r_counter_i + 1'b1;
                    r_counter_q <= r_counter_q - 1'b1;
                end

                2'b01: begin
                    // Complex CW Tone: I=Cos, Q=Sin
                    pattern_i <= lut_cos[r_phase];
                    pattern_q <= lut_sin[r_phase];
                    r_phase   <= r_phase + 1'b1; // Advance phase
                end

                2'b10: begin
                    // PRBS LFSR Mode
                    pattern_i <= r_lfsr_i;
                    pattern_q <= r_lfsr_q;
                    r_lfsr_i  <= {r_lfsr_i[14:0], r_lfsr_i[15] ^ r_lfsr_i[13] ^ r_lfsr_i[12] ^ r_lfsr_i[10]};
                    r_lfsr_q  <= {r_lfsr_q[14:0], r_lfsr_q[15] ^ r_lfsr_q[14] ^ r_lfsr_q[11] ^ r_lfsr_q[9]};
                end

                default: begin
                    pattern_i <= 16'd0;
                    pattern_q <= 16'd0;
                end
            endcase
        end else begin
            pattern_valid <= 1'b0;
            pattern_last  <= 1'b0;
        end
    end

endmodule
