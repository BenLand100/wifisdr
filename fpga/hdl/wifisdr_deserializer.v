// ==============================================================================
// WiFiSDR Dual-Lane Bus Deserializer
//
// Lane 0 (I) and Lane 1 (Q) are received by fully independent preamble
// detectors in the 240 MHz domain (wifisdr_lane_rx) so the 5-20 cycle software
// launch skew between the two ESP32 cores is irrelevant. Each lane's samples are
// captured by the phase-locked 80 MHz clock (3:1 from the same MMCM -> no CDC
// FIFO needed) into a small elastic FIFO, and a merger re-pairs I with Q using
// the per-lane frame-start flags. Lane desync (missed preamble on one lane, a
// dropped sample, FIFO overflow) is detected and self-heals at the next frame.
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_deserializer (
    input  wire        clk_240m,       // 240 MHz sampling clock
    input  wire        clk_80m,        // 80 MHz word clock (phase locked to clk_240m)
    input  wire        reset,          // Active-high synchronous reset (80 MHz domain)

    input  wire [7:0]  lane0_pins,     // Core 0 GPIOs - I channel
    input  wire [7:0]  lane1_pins,     // Core 1 GPIOs - Q channel

    // Paired samples, synchronous to clk_80m
    output reg  [7:0]  sample_i,
    output reg  [7:0]  sample_q,
    output reg         sample_valid,
    output reg         sample_sync,    // first sample of a frame
    output reg         lane_error      // pulse: lane desync / overflow detected
);

    localparam [5:0] LONE_TIMEOUT = 6'd32;

    // -------------------------------------------------------------------------
    // 1. Independent lane receivers (240 MHz)
    // -------------------------------------------------------------------------
    wire [7:0] l0_byte, l1_byte;
    wire       l0_sync, l1_sync, l0_valid, l1_valid;

    // Reset re-timed into the 240 MHz domain (clocks are phase related)
    reg rst_240_d1, rst_240;
    always @(posedge clk_240m) begin
        rst_240_d1 <= reset;
        rst_240    <= rst_240_d1;
    end

    wifisdr_lane_rx #(.PREAMBLE_BYTE(8'h5A)) lane0_rx (
        .clk_240m (clk_240m), .reset(rst_240), .pins(lane0_pins),
        .out_byte (l0_byte), .out_sync(l0_sync), .out_valid(l0_valid)
    );

    wifisdr_lane_rx #(.PREAMBLE_BYTE(8'hA5)) lane1_rx (
        .clk_240m (clk_240m), .reset(rst_240), .pins(lane1_pins),
        .out_byte (l1_byte), .out_sync(l1_sync), .out_valid(l1_valid)
    );

    // -------------------------------------------------------------------------
    // 2. 80 MHz capture + per-lane elastic FIFOs
    // -------------------------------------------------------------------------
    reg [8:0] cap0, cap1;
    reg       cap0_v, cap1_v;
    always @(posedge clk_80m) begin
        cap0   <= {l0_sync, l0_byte};
        cap1   <= {l1_sync, l1_byte};
        cap0_v <= l0_valid & ~reset;
        cap1_v <= l1_valid & ~reset;
    end

    wire [8:0] f0_data, f1_data;
    wire       f0_empty, f1_empty, f0_ovf, f1_ovf;
    reg        pop0, pop1;

    wifisdr_sfifo #(.DATA_WIDTH(9), .ADDR_WIDTH(5)) fifo0 (
        .clk(clk_80m), .reset(reset), .wr_en(cap0_v), .wr_data(cap0),
        .rd_en(pop0), .rd_data(f0_data), .empty(f0_empty), .overflow(f0_ovf)
    );
    wifisdr_sfifo #(.DATA_WIDTH(9), .ADDR_WIDTH(5)) fifo1 (
        .clk(clk_80m), .reset(reset), .wr_en(cap1_v), .wr_data(cap1),
        .rd_en(pop1), .rd_data(f1_data), .empty(f1_empty), .overflow(f1_ovf)
    );

    // -------------------------------------------------------------------------
    // 3. Merger: pair I/Q using frame-start flags
    // -------------------------------------------------------------------------
    wire s0 = f0_data[8];
    wire s1 = f1_data[8];
    wire both    = ~f0_empty & ~f1_empty;
    wire lone    = f0_empty ^ f1_empty;

    reg        locked;
    reg [5:0]  lone_cnt;

    always @(*) begin
        pop0 = 1'b0;
        pop1 = 1'b0;
        if (both) begin
            if (s0 == s1) begin
                pop0 = 1'b1;
                pop1 = 1'b1;
            end else if (s0) begin
                pop1 = 1'b1;       // lane 1 has stale data, discard until it syncs
            end else begin
                pop0 = 1'b1;
            end
        end else if (lone && lone_cnt == LONE_TIMEOUT) begin
            pop0 = ~f0_empty;      // other lane never produced a partner: discard
            pop1 = ~f1_empty;
        end
    end

    always @(posedge clk_80m) begin
        if (reset) begin
            locked       <= 1'b0;
            lone_cnt     <= 6'd0;
            sample_i     <= 8'd0;
            sample_q     <= 8'd0;
            sample_valid <= 1'b0;
            sample_sync  <= 1'b0;
            lane_error   <= 1'b0;
        end else begin
            sample_valid <= 1'b0;
            sample_sync  <= 1'b0;
            lane_error   <= f0_ovf | f1_ovf;

            if (f0_ovf | f1_ovf)
                locked <= 1'b0;

            if (lone) begin
                if (lone_cnt != LONE_TIMEOUT) begin
                    lone_cnt <= lone_cnt + 1'b1;
                    if (lone_cnt == LONE_TIMEOUT - 1'b1) begin
                        locked     <= 1'b0;
                        lane_error <= 1'b1;
                    end
                end
            end else begin
                lone_cnt <= 6'd0;
            end

            if (both) begin
                if (s0 == s1) begin
                    if (s0) begin
                        locked <= 1'b1;
                    end
                    if (s0 || locked) begin
                        sample_i     <= f0_data[7:0];
                        sample_q     <= f1_data[7:0];
                        sample_valid <= 1'b1;
                        sample_sync  <= s0;
                    end
                end else begin
                    if (locked) lane_error <= 1'b1;
                    locked <= 1'b0;
                end
            end
        end
    end

endmodule
