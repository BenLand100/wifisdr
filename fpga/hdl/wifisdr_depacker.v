// ==============================================================================
// WiFiSDR Sample Depacker & Frame Integrity Engine
// Unpacks 20-bit SIMD pairs into sign-extended 16-bit I and Q streams
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_depacker (
    input  wire        clk_120m,
    input  wire        reset,

    // Stream from Deserializer Lane 0
    input  wire [7:0]  lane0_byte,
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

    // Frame state machine
    localparam ST_WAIT_SYNC = 3'd0;
    localparam ST_HEADER    = 3'd1;
    localparam ST_PAYLOAD   = 3'd2;
    localparam ST_TRAILER   = 3'd3;

    reg [2:0]  state;
    reg [2:0]  hdr_byte_cnt;
    reg [31:0] r_seq_id;
    reg [31:0] r_layout;

    reg [5:0]  payload_byte_cnt;  // 0..39 bytes per group
    reg [10:0] group_cnt;         // 0..1023 groups per unit
    reg [2:0]  trailer_byte_cnt;
    reg [31:0] r_rx_crc;
    reg [31:0] r_calc_crc;
    reg [31:0] r_end_marker;

    // Buffer for group byte accumulation
    reg [7:0]  byte_buf [0:39];
    reg [4:0]  emit_pair_idx;
    reg        emitting;

    // Sign extension helper
    function [15:0] sign_ext_10(input [9:0] in);
        sign_ext_10 = {{6{in[9]}}, in};
    endfunction

    always @(posedge clk_120m or posedge reset) begin
        if (reset) begin
            state            <= ST_WAIT_SYNC;
            hdr_byte_cnt     <= 3'd0;
            payload_byte_cnt <= 6'd0;
            group_cnt        <= 11'd0;
            trailer_byte_cnt <= 3'd0;
            r_seq_id         <= 32'd0;
            r_layout         <= 32'd0;
            r_calc_crc       <= 32'd0;
            r_rx_crc         <= 32'd0;
            r_end_marker     <= 32'd0;
            sample_i         <= 16'd0;
            sample_q         <= 16'd0;
            sample_valid     <= 1'b0;
            sample_last      <= 1'b0;
            current_seq      <= 32'd0;
            frame_count      <= 32'd0;
            crc_mismatch     <= 1'b0;
            frame_active     <= 1'b0;
            emitting         <= 1'b0;
            emit_pair_idx    <= 5'd0;
        end else begin
            sample_valid <= 1'b0;
            sample_last  <= 1'b0;

            // Direct sync reset
            if (lane0_sync) begin
                state            <= ST_HEADER;
                hdr_byte_cnt     <= 3'd0;
                payload_byte_cnt <= 6'd0;
                group_cnt        <= 11'd0;
                trailer_byte_cnt <= 3'd0;
                r_calc_crc       <= 32'd0;
                frame_active     <= 1'b1;
                emitting         <= 1'b0;
            end else begin
                case (state)
                    ST_WAIT_SYNC: begin
                        frame_active <= 1'b0;
                    end

                    ST_HEADER: begin
                        if (lane0_valid) begin
                            if (hdr_byte_cnt < 3'd4)
                                r_seq_id[hdr_byte_cnt*8 +: 8] <= lane0_byte;
                            else
                                r_layout[(hdr_byte_cnt-4)*8 +: 8] <= lane0_byte;

                            if (hdr_byte_cnt == 3'd7) begin
                                current_seq      <= r_seq_id;
                                state            <= ST_PAYLOAD;
                                payload_byte_cnt <= 6'd0;
                                group_cnt        <= 11'd0;
                            end else begin
                                hdr_byte_cnt <= hdr_byte_cnt + 1'b1;
                            end
                        end
                    end

                    ST_PAYLOAD: begin
                        if (lane0_valid) begin
                            byte_buf[payload_byte_cnt] <= lane0_byte;

                            // When 2 bytes arrive (1 sample pair lower bits)
                            if (payload_byte_cnt < 6'd32 && payload_byte_cnt[0] == 1'b1) begin
                                // Emit preliminary sample pair from low 16 bits
                                sample_i     <= sign_ext_10({byte_buf[payload_byte_cnt - 1][7:0], lane0_byte[1:0]});
                                sample_q     <= sign_ext_10({4'b0000, lane0_byte[7:2]});
                                sample_valid <= 1'b1;
                                r_calc_crc   <= r_calc_crc ^ {16'h0000, lane0_byte, byte_buf[payload_byte_cnt - 1]};
                            end

                            if (payload_byte_cnt == 6'd39) begin
                                payload_byte_cnt <= 6'd0;
                                if (group_cnt == 11'd1023) begin
                                    state            <= ST_TRAILER;
                                    trailer_byte_cnt <= 3'd0;
                                end else begin
                                    group_cnt <= group_cnt + 1'b1;
                                end
                            end else begin
                                payload_byte_cnt <= payload_byte_cnt + 1'b1;
                            end
                        end
                    end

                    ST_TRAILER: begin
                        if (lane0_valid) begin
                            if (trailer_byte_cnt < 3'd4)
                                r_rx_crc[trailer_byte_cnt*8 +: 8] <= lane0_byte;
                            else
                                r_end_marker[(trailer_byte_cnt-4)*8 +: 8] <= lane0_byte;

                            if (trailer_byte_cnt == 3'd7) begin
                                state        <= ST_WAIT_SYNC;
                                frame_active <= 1'b0;
                                frame_count  <= frame_count + 1'b1;
                                sample_last  <= 1'b1;

                                // Verify CRC and End Marker (0x55AA55AA)
                                if (r_calc_crc != r_rx_crc || {lane0_byte, r_end_marker[23:0]} != 32'h55AA55AA) begin
                                    crc_mismatch <= 1'b1;
                                end else begin
                                    crc_mismatch <= 1'b0;
                                end
                            end else begin
                                trailer_byte_cnt <= trailer_byte_cnt + 1'b1;
                            end
                        end
                    end

                    default: state <= ST_WAIT_SYNC;
                endcase
            end
        end
    end

endmodule
