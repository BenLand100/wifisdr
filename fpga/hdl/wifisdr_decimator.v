// ==============================================================================
// WiFiSDR Multi-Rate PL Decimator & Anti-Aliasing Boxcar Filter
// Downsamples incoming physical stream (60.0 MSPS or test modes) to selectable standard rates:
//   - Rate 1 / 0: Bypass (60.0 MSPS / full speed)
//   - Rate 2    : 30.0 MSPS (2:1 decimation)
//   - Rate 3    : 20.0 MSPS (3:1 decimation)
//   - Rate 4    : 15.0 MSPS (4:1 decimation)
//   - Rate 6    : 10.0 MSPS (6:1 decimation)
//   - Rate 8    :  7.5 MSPS (8:1 decimation)
//   - Rate 12   :  5.0 MSPS (12:1 decimation)
//   - Rate 16   : 3.75 MSPS (16:1 decimation)
//   - Rate 24   :  2.5 MSPS (24:1 decimation)
//   - Rate 30   :  2.0 MSPS (30:1 decimation)
//   - Rate 32   : 1.875 MSPS (32:1 decimation)
//   - Rate 60   :  1.0 MSPS (60:1 decimation)
//   - Rate 64   : 0.9375 MSPS (64:1 decimation)
//
// Automatically manages 16,384-sample packet boundaries (TLAST) so AXI DMA
// S2MM Scatter-Gather descriptors always receive exact 64 KiB frames.
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_decimator (
    input  wire        clk,
    input  wire        reset,

    // Input Stream (up to 80 MSPS @ 120 MHz clk domain)
    input  wire [31:0] in_data,       // {in_q[15:0], in_i[15:0]}
    input  wire        in_valid,

    // Decimation Control (from AXI-Lite CR[23:16])
    input  wire [7:0]  cfg_decim_rate, // 1..64 integer decimation factor

    // Decimated Output Stream (to wifisdr_axis_out)
    output reg  [31:0] out_data,
    output reg         out_valid,
    output reg         out_last
);

    wire signed [15:0] in_sample_i = in_data[15:0];
    wire signed [15:0] in_sample_q = in_data[31:16];

    // Decode decimation factor and Q16 reciprocal
    reg [6:0]  decim_m;
    reg [16:0] recip_q16;
    reg        is_bypass;

    always @(*) begin
        if (cfg_decim_rate <= 8'd1 || cfg_decim_rate > 8'd64) begin
            decim_m   = 7'd1;
            recip_q16 = 17'd65536;
            is_bypass = 1'b1;
        end else begin
            decim_m   = cfg_decim_rate[6:0];
            is_bypass = 1'b0;
            case (cfg_decim_rate[6:0])
                7'd2:  recip_q16 = 17'd32768;
                7'd3:  recip_q16 = 17'd21845;
                7'd4:  recip_q16 = 17'd16384;
                7'd5:  recip_q16 = 17'd13107;
                7'd6:  recip_q16 = 17'd10923;
                7'd7:  recip_q16 = 17'd9362;
                7'd8:  recip_q16 = 17'd8192;
                7'd9:  recip_q16 = 17'd7282;
                7'd10: recip_q16 = 17'd6554;
                7'd11: recip_q16 = 17'd5958;
                7'd12: recip_q16 = 17'd5461;
                7'd13: recip_q16 = 17'd5041;
                7'd14: recip_q16 = 17'd4681;
                7'd15: recip_q16 = 17'd4369;
                7'd16: recip_q16 = 17'd4096;
                7'd17: recip_q16 = 17'd3855;
                7'd18: recip_q16 = 17'd3641;
                7'd19: recip_q16 = 17'd3449;
                7'd20: recip_q16 = 17'd3277;
                7'd21: recip_q16 = 17'd3121;
                7'd22: recip_q16 = 17'd2979;
                7'd23: recip_q16 = 17'd2849;
                7'd24: recip_q16 = 17'd2731;
                7'd25: recip_q16 = 17'd2621;
                7'd26: recip_q16 = 17'd2521;
                7'd27: recip_q16 = 17'd2427;
                7'd28: recip_q16 = 17'd2341;
                7'd29: recip_q16 = 17'd2260;
                7'd30: recip_q16 = 17'd2185;
                7'd31: recip_q16 = 17'd2114;
                7'd32: recip_q16 = 17'd2048;
                7'd33: recip_q16 = 17'd1986;
                7'd34: recip_q16 = 17'd1928;
                7'd35: recip_q16 = 17'd1872;
                7'd36: recip_q16 = 17'd1820;
                7'd37: recip_q16 = 17'd1771;
                7'd38: recip_q16 = 17'd1725;
                7'd39: recip_q16 = 17'd1680;
                7'd40: recip_q16 = 17'd1638;
                7'd41: recip_q16 = 17'd1598;
                7'd42: recip_q16 = 17'd1560;
                7'd43: recip_q16 = 17'd1524;
                7'd44: recip_q16 = 17'd1489;
                7'd45: recip_q16 = 17'd1456;
                7'd46: recip_q16 = 17'd1425;
                7'd47: recip_q16 = 17'd1394;
                7'd48: recip_q16 = 17'd1365;
                7'd49: recip_q16 = 17'd1337;
                7'd50: recip_q16 = 17'd1311;
                7'd51: recip_q16 = 17'd1285;
                7'd52: recip_q16 = 17'd1260;
                7'd53: recip_q16 = 17'd1237;
                7'd54: recip_q16 = 17'd1214;
                7'd55: recip_q16 = 17'd1192;
                7'd56: recip_q16 = 17'd1170;
                7'd57: recip_q16 = 17'd1150;
                7'd58: recip_q16 = 17'd1130;
                7'd59: recip_q16 = 17'd1111;
                7'd60: recip_q16 = 17'd1092;
                7'd61: recip_q16 = 17'd1074;
                7'd62: recip_q16 = 17'd1057;
                7'd63: recip_q16 = 17'd1040;
                7'd64: recip_q16 = 17'd1024;
                default: recip_q16 = 17'd65536;
            endcase
        end
    end

    // 22-bit signed accumulators (supports up to 64 sums of 16-bit values: max +/- 2,097,152)
    reg signed [21:0] acc_i;
    reg signed [21:0] acc_q;
    reg [6:0]         sub_cnt;

    // 16,384-sample packet counter for AXI DMA S2MM descriptor alignment
    reg [13:0]        pkt_sample_cnt;

    wire signed [21:0] ext_i = {{6{in_sample_i[15]}}, in_sample_i};
    wire signed [21:0] ext_q = {{6{in_sample_q[15]}}, in_sample_q};

    wire signed [21:0] next_sum_i = acc_i + ext_i;
    wire signed [21:0] next_sum_q = acc_q + ext_q;

    // Register reciprocal to break static control timing path from AXI register
    reg signed [17:0] recip_r;
    always @(posedge clk) begin
        if (reset)
            recip_r <= 18'sd65536;
        else
            recip_r <= $signed({1'b0, recip_q16});
    end

    // Direct DSP48E1 multiply-accumulate with rounding
    (* use_dsp = "yes" *) wire signed [39:0] rounded_i = next_sum_i * recip_r + 40'sd32768;
    (* use_dsp = "yes" *) wire signed [39:0] rounded_q = next_sum_q * recip_r + 40'sd32768;
    wire signed [15:0] next_avg_i = rounded_i[31:16];
    wire signed [15:0] next_avg_q = rounded_q[31:16];

    always @(posedge clk) begin
        if (reset) begin
            acc_i          <= 22'sd0;
            acc_q          <= 22'sd0;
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
                    // Bypass mode: Pass through directly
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
