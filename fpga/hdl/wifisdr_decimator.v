// ==============================================================================
// WiFiSDR Multi-Rate PL Decimator & Anti-Aliasing Boxcar Filter
// Downsamples 80 MSPS input stream to selectable standard rates:
//   - Rate 1 / 0: Bypass (80.0 MSPS, 1:1)
//   - Rate 2    : 40.0 MSPS (2:1 decimation, 1-bit shift)
//   - Rate 4    : 20.0 MSPS (4:1 decimation, 2-bit shift)
//   - Rate 8    : 10.0 MSPS (8:1 decimation, 3-bit shift)
//   - Rate 16   :  5.0 MSPS (16:1 decimation, 4-bit shift)
//   - Rate 32   :  2.5 MSPS (32:1 decimation, 5-bit shift)
//   - Rate 64   : 1.25 MSPS (64:1 decimation, 6-bit shift)
//
// Automatically manages 16,384-sample packet boundaries (TLAST) so AXI DMA
// S2MM Scatter-Gather descriptors always receive exact 64 KiB frames.
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_decimator (
    input  wire        clk,
    input  wire        reset,

    // Input Stream (80 MSPS @ 120 MHz clk domain)
    input  wire [31:0] in_data,       // {in_q[15:0], in_i[15:0]}
    input  wire        in_valid,

    // Decimation Control (from AXI-Lite CR[23:16])
    input  wire [7:0]  cfg_decim_rate, // 1=80M, 2=40M, 4=20M, 8=10M, 16=5M, 32=2.5M, 64=1.25M

    // Decimated Output Stream (to wifisdr_axis_out)
    output reg  [31:0] out_data,
    output reg         out_valid,
    output reg         out_last
);

    wire signed [15:0] in_sample_i = in_data[15:0];
    wire signed [15:0] in_sample_q = in_data[31:16];

    // Decode decimation factor and shift amount
    reg [6:0] decim_m;
    reg [2:0] shift_bits;
    reg       is_bypass;

    always @(*) begin
        case (cfg_decim_rate)
            8'd2:    begin decim_m = 7'd2;   shift_bits = 3'd1; is_bypass = 1'b0; end
            8'd4:    begin decim_m = 7'd4;   shift_bits = 3'd2; is_bypass = 1'b0; end
            8'd8:    begin decim_m = 7'd8;   shift_bits = 3'd3; is_bypass = 1'b0; end
            8'd16:   begin decim_m = 7'd16;  shift_bits = 3'd4; is_bypass = 1'b0; end
            8'd32:   begin decim_m = 7'd32;  shift_bits = 3'd5; is_bypass = 1'b0; end
            8'd64:   begin decim_m = 7'd64;  shift_bits = 3'd6; is_bypass = 1'b0; end
            default: begin decim_m = 7'd1;   shift_bits = 3'd0; is_bypass = 1'b1; end // 0 or 1 = bypass
        endcase
    end

    // 24-bit signed accumulators (supports up to 64 sums of 16-bit values without overflow)
    reg signed [23:0] acc_i;
    reg signed [23:0] acc_q;
    reg [6:0]         sub_cnt;

    // 16,384-sample packet counter for AXI DMA S2MM descriptor alignment
    reg [13:0]        pkt_sample_cnt;

    wire signed [23:0] ext_i = {{8{in_sample_i[15]}}, in_sample_i};
    wire signed [23:0] ext_q = {{8{in_sample_q[15]}}, in_sample_q};

    wire signed [23:0] next_sum_i = acc_i + ext_i;
    wire signed [23:0] next_sum_q = acc_q + ext_q;
    wire signed [15:0] next_avg_i = next_sum_i >>> shift_bits;
    wire signed [15:0] next_avg_q = next_sum_q >>> shift_bits;

    always @(posedge clk) begin
        if (reset) begin
            acc_i          <= 24'sd0;
            acc_q          <= 24'sd0;
            sub_cnt        <= 7'd0;
            pkt_sample_cnt <= 14'd0;
            out_data       <= 32'd0;
            out_valid      <= 1'b0;
            out_last       <= 1'b0;
        end else begin
            out_valid <= 1'b0;
            out_last  <= 1'b0;

            if (in_valid) begin
                if (is_bypass) begin
                    // Bypass mode (80 MSPS): Pass through directly
                    out_data  <= in_data;
                    out_valid <= 1'b1;
                    sub_cnt   <= 7'd0;

                    if (pkt_sample_cnt == 14'd16383) begin
                        pkt_sample_cnt <= 14'd0;
                        out_last       <= 1'b1;
                    end else begin
                        pkt_sample_cnt <= pkt_sample_cnt + 1'b1;
                        out_last       <= 1'b0;
                    end
                end else begin
                    // Decimation mode
                    if (sub_cnt == 7'd0) begin
                        acc_i   <= ext_i;
                        acc_q   <= ext_q;
                        sub_cnt <= 7'd1;
                    end else if (sub_cnt == (decim_m - 1'b1)) begin
                        // Reached decimation boundary: emit filtered average
                        out_data  <= {next_avg_q, next_avg_i};
                        out_valid <= 1'b1;
                        sub_cnt   <= 7'd0;

                        if (pkt_sample_cnt == 14'd16383) begin
                            pkt_sample_cnt <= 14'd0;
                            out_last       <= 1'b1;
                        end else begin
                            pkt_sample_cnt <= pkt_sample_cnt + 1'b1;
                            out_last       <= 1'b0;
                        end
                    end else begin
                        acc_i   <= acc_i + ext_i;
                        acc_q   <= acc_q + ext_q;
                        sub_cnt <= sub_cnt + 1'b1;
                    end
                end
            end
        end
    end

endmodule
