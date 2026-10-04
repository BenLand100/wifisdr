// ==============================================================================
// WiFiSDR Unified 16-Bit Bus Deserializer & Preamble Synchronizer
// Samples Lane 0 (I) and Lane 1 (Q) jointly with Gray-coded CDC FIFO
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_deserializer (
    input  wire        clk_240m,       // 240 MHz sampling clock
    input  wire        clk_120m,       // 120 MHz word processing clock
    input  wire        reset,          // Active-high synchronous reset

    // Raw physical pins
    input  wire [7:0]  lane0_pins,     // Core 0 GPIOs (Bank 34 J5) - I channel
    input  wire [7:0]  lane1_pins,     // Core 1 GPIOs (Bank 34 J5) - Q channel

    // Aligned byte outputs synchronous to clk_120m
    output reg  [7:0]  lane0_byte,     // Recovered I byte
    output reg         lane0_valid,    // I byte valid
    output reg         lane0_sync,     // Frame start indicator

    output reg  [7:0]  lane1_byte,     // Recovered Q byte
    output reg         lane1_valid,    // Q byte valid
    output reg         lane1_sync      // Frame start indicator
);

    // State encoding (240 MHz domain)
    localparam ST_IDLE     = 2'd0;
    localparam ST_PREAMBLE = 2'd1;
    localparam ST_PAYLOAD  = 2'd2;
    localparam ST_TRAILER  = 2'd3;

    // -------------------------------------------------------------------------
    // 1. Dual-Rank Synchronizers (240 MHz Clock Domain)
    // -------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [15:0] r_sync0, r_sync1;

    always @(posedge clk_240m or posedge reset) begin
        if (reset) begin
            r_sync0 <= 16'h0000;
            r_sync1 <= 16'h0000;
        end else begin
            r_sync0 <= {lane1_pins, lane0_pins};
            r_sync1 <= r_sync0;
        end
    end

    // -------------------------------------------------------------------------
    // 2. Bus Framer & Phase Alignment (240 MHz Clock Domain)
    // -------------------------------------------------------------------------
    reg [1:0]  state;
    reg [1:0]  div3_cnt;
    reg [15:0] sample_cnt;
    reg [3:0]  preamble_cnt;

    reg        fifo_wr_en;
    reg [16:0] fifo_wr_data; // Bit 16 = sync flag, Bits [15:0] = {Q, I}
    wire       fifo_wr_full;

    always @(posedge clk_240m or posedge reset) begin
        if (reset) begin
            state        <= ST_IDLE;
            div3_cnt     <= 2'd0;
            sample_cnt   <= 16'd0;
            preamble_cnt <= 4'd0;
            fifo_wr_en   <= 1'b0;
            fifo_wr_data <= 17'd0;
        end else begin
            fifo_wr_en <= 1'b0;

            case (state)
                ST_IDLE: begin
                    div3_cnt   <= 2'd0;
                    sample_cnt <= 16'd0;
                    if (r_sync1 == 16'hA55A) begin
                        preamble_cnt <= 4'd1;
                        state        <= ST_PREAMBLE;
                    end
                end

                ST_PREAMBLE: begin
                    if (r_sync1 == 16'hA55A) begin
                        if (preamble_cnt < 4'd15)
                            preamble_cnt <= preamble_cnt + 1'b1;
                    end else begin
                        // Transition out of preamble: Sample 0 begins on this cycle
                        if (preamble_cnt >= 4'd2) begin
                            // Emit frame sync token to 80 MHz domain
                            fifo_wr_en   <= 1'b1;
                            fifo_wr_data <= {1'b1, 16'h0000};
                            div3_cnt     <= 2'd0;
                            sample_cnt   <= 16'd0;
                            state        <= ST_PAYLOAD;
                        end else begin
                            state <= ST_IDLE;
                        end
                    end
                end

                ST_PAYLOAD: begin
                    if (div3_cnt == 2'd2) begin
                        div3_cnt <= 2'd0;
                    end else begin
                        div3_cnt <= div3_cnt + 1'b1;
                    end

                    // Sample at center of 3-cycle sample window (4.17 ns after edge, 4.17 ns before next edge)
                    if (div3_cnt == 2'd1) begin
                        fifo_wr_en   <= 1'b1;
                        fifo_wr_data <= {1'b0, r_sync1}; // {Q[7:0], I[7:0]}
                        if (sample_cnt == 16'd16383) begin
                            state <= ST_TRAILER;
                        end else begin
                            sample_cnt <= sample_cnt + 1'b1;
                        end
                    end
                end

                ST_TRAILER: begin
                    // Absorb trailer (0x55AA) and return to IDLE
                    if (sample_cnt == 16'd16395) begin
                        state <= ST_IDLE;
                    end else begin
                        sample_cnt <= sample_cnt + 1'b1;
                    end
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // 3. Unified 17-Bit CDC FIFO (240 MHz -> 120 MHz)
    // -------------------------------------------------------------------------
    wire        fifo_rd_en;
    wire [16:0] fifo_rd_data;
    wire        fifo_rd_empty;

    wifisdr_cdc_fifo #(
        .DATA_WIDTH(17),
        .ADDR_WIDTH(5)  // Depth = 32 entries
    ) fifo_inst (
        .wr_clk   (clk_240m),
        .wr_rst   (reset),
        .wr_en    (fifo_wr_en),
        .wr_data  (fifo_wr_data),
        .wr_full  (fifo_wr_full),
        .rd_clk   (clk_120m),
        .rd_rst   (reset),
        .rd_en    (fifo_rd_en),
        .rd_data  (fifo_rd_data),
        .rd_empty (fifo_rd_empty)
    );

    assign fifo_rd_en = ~fifo_rd_empty;

    // -------------------------------------------------------------------------
    // 4. Output Registers (120 MHz Processing Domain)
    // -------------------------------------------------------------------------
    always @(posedge clk_120m or posedge reset) begin
        if (reset) begin
            lane0_byte  <= 8'h00;
            lane0_valid <= 1'b0;
            lane0_sync  <= 1'b0;
            lane1_byte  <= 8'h00;
            lane1_valid <= 1'b0;
            lane1_sync  <= 1'b0;
        end else begin
            lane0_valid <= fifo_rd_en & ~fifo_rd_data[16];
            lane1_valid <= fifo_rd_en & ~fifo_rd_data[16];
            lane0_sync  <= fifo_rd_en &  fifo_rd_data[16];
            lane1_sync  <= fifo_rd_en &  fifo_rd_data[16];
            lane0_byte  <= fifo_rd_data[7:0];   // I sample
            lane1_byte  <= fifo_rd_data[15:8];  // Q sample
        end
    end

endmodule
