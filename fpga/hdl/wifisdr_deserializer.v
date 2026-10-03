// ==============================================================================
// WiFiSDR Dual-Lane GPIO Bus Deserializer & Marker Detector
// Uses Gray-coded CDC FIFOs for robust 240 MHz -> 120 MHz domain crossing
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_deserializer (
    input  wire        clk_240m,       // 240 MHz sampling clock
    input  wire        clk_120m,       // 120 MHz word processing clock
    input  wire        reset,          // Active-high synchronous reset

    // Raw physical pins
    input  wire [7:0]  lane0_pins,     // Core 0 GPIOs
    input  wire [7:0]  lane1_pins,     // Core 1 GPIOs

    // Aligned byte outputs synchronous to clk_120m
    output reg  [7:0]  lane0_byte,
    output reg         lane0_valid,
    output reg         lane0_sync,

    output reg  [7:0]  lane1_byte,
    output reg         lane1_valid,
    output reg         lane1_sync
);

    // State encoding
    localparam ST_IDLE      = 2'b00;
    localparam ST_MARKER    = 2'b01;
    localparam ST_DELIMITER = 2'b10;
    localparam ST_ACTIVE    = 2'b11;

    // -------------------------------------------------------------------------
    // Lane 0: 240 MHz Synchronizers & Marker Detector
    // -------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [7:0] r_sync0_l0, r_sync1_l0;
    always @(posedge clk_240m or posedge reset) begin
        if (reset) begin
            r_sync0_l0 <= 8'h00;
            r_sync1_l0 <= 8'h00;
        end else begin
            r_sync0_l0 <= lane0_pins;
            r_sync1_l0 <= r_sync0_l0;
        end
    end

    reg [1:0]  state_l0;
    reg [7:0]  ff_cnt_l0;
    reg        phase_l0;

    reg        fifo_wr_en_l0;
    reg [8:0]  fifo_wr_data_l0;
    wire       fifo_wr_full_l0;

    wire       fifo_rd_en_l0;
    wire [8:0] fifo_rd_data_l0;
    wire       fifo_rd_empty_l0;

    always @(posedge clk_240m or posedge reset) begin
        if (reset) begin
            state_l0        <= ST_IDLE;
            ff_cnt_l0       <= 8'd0;
            phase_l0        <= 1'b0;
            fifo_wr_en_l0   <= 1'b0;
            fifo_wr_data_l0 <= 9'd0;
        end else begin
            fifo_wr_en_l0 <= 1'b0;

            case (state_l0)
                ST_IDLE: begin
                    if (r_sync1_l0 == 8'hFF) begin
                        ff_cnt_l0 <= 8'd1;
                        state_l0  <= ST_MARKER;
                    end
                end

                ST_MARKER: begin
                    if (r_sync1_l0 == 8'hFF) begin
                        if (ff_cnt_l0 < 8'd250)
                            ff_cnt_l0 <= ff_cnt_l0 + 1'b1;
                    end else if (r_sync1_l0 == 8'h00 && ff_cnt_l0 > 8'd50) begin
                        // Falling edge of marker: emit sync token into FIFO
                        fifo_wr_en_l0   <= 1'b1;
                        fifo_wr_data_l0 <= {1'b1, 8'h00}; // Bit 8 = sync
                        ff_cnt_l0       <= 8'd0;
                        state_l0        <= ST_DELIMITER;
                    end else begin
                        state_l0 <= ST_IDLE;
                    end
                end

                ST_DELIMITER: begin
                    // Skip remaining cycle of 0x00 delimiter, prepare phase for Byte 0
                    phase_l0  <= 1'b0;
                    ff_cnt_l0 <= 8'd0;
                    state_l0  <= ST_ACTIVE;
                end

                ST_ACTIVE: begin
                    phase_l0 <= ~phase_l0;
                    if (phase_l0 == 1'b1) begin
                        // Sample stable center of 2-cycle byte window
                        fifo_wr_en_l0   <= 1'b1;
                        fifo_wr_data_l0 <= {1'b0, r_sync1_l0};
                    end

                    // Only declare marker if 0xFF is held for >50 consecutive cycles
                    if (r_sync1_l0 == 8'hFF) begin
                        if (ff_cnt_l0 < 8'd250)
                            ff_cnt_l0 <= ff_cnt_l0 + 1'b1;
                        if (ff_cnt_l0 > 8'd50)
                            state_l0 <= ST_MARKER;
                    end else begin
                        ff_cnt_l0 <= 8'd0;
                    end
                end

                default: state_l0 <= ST_IDLE;
            endcase
        end
    end

    // Lane 0 CDC FIFO instance
    wifisdr_cdc_fifo #(
        .DATA_WIDTH(9),
        .ADDR_WIDTH(3)
    ) fifo_l0_inst (
        .wr_clk   (clk_240m),
        .wr_rst   (reset),
        .wr_en    (fifo_wr_en_l0),
        .wr_data  (fifo_wr_data_l0),
        .wr_full  (fifo_wr_full_l0),
        .rd_clk   (clk_120m),
        .rd_rst   (reset),
        .rd_en    (fifo_rd_en_l0),
        .rd_data  (fifo_rd_data_l0),
        .rd_empty (fifo_rd_empty_l0)
    );

    assign fifo_rd_en_l0 = ~fifo_rd_empty_l0;

    always @(posedge clk_240m) begin
        if (fifo_wr_en_l0 && fifo_wr_full_l0) begin
            $display("[DESER] WARNING: FIFO FULL, DROPPED BYTE!");
        end
    end

    always @(posedge clk_120m or posedge reset) begin
        if (reset) begin
            lane0_byte  <= 8'h00;
            lane0_valid <= 1'b0;
            lane0_sync  <= 1'b0;
        end else begin
            if (~fifo_rd_empty_l0) begin
                lane0_byte  <= fifo_rd_data_l0[7:0];
                lane0_sync  <= fifo_rd_data_l0[8];
                lane0_valid <= ~fifo_rd_data_l0[8];
            end else begin
                lane0_byte  <= 8'h00;
                lane0_valid <= 1'b0;
                lane0_sync  <= 1'b0;
            end
        end
    end

    // -------------------------------------------------------------------------
    // Lane 1: 240 MHz Synchronizers & Marker Detector
    // -------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [7:0] r_sync0_l1, r_sync1_l1;
    always @(posedge clk_240m or posedge reset) begin
        if (reset) begin
            r_sync0_l1 <= 8'h00;
            r_sync1_l1 <= 8'h00;
        end else begin
            r_sync0_l1 <= lane1_pins;
            r_sync1_l1 <= r_sync0_l1;
        end
    end

    reg [1:0]  state_l1;
    reg [7:0]  ff_cnt_l1;
    reg        phase_l1;

    reg        fifo_wr_en_l1;
    reg [8:0]  fifo_wr_data_l1;
    wire       fifo_wr_full_l1;

    wire       fifo_rd_en_l1;
    wire [8:0] fifo_rd_data_l1;
    wire       fifo_rd_empty_l1;

    always @(posedge clk_240m or posedge reset) begin
        if (reset) begin
            state_l1        <= ST_IDLE;
            ff_cnt_l1       <= 8'd0;
            phase_l1        <= 1'b0;
            fifo_wr_en_l1   <= 1'b0;
            fifo_wr_data_l1 <= 9'd0;
        end else begin
            fifo_wr_en_l1 <= 1'b0;

            case (state_l1)
                ST_IDLE: begin
                    if (r_sync1_l1 == 8'hFF) begin
                        ff_cnt_l1 <= 8'd1;
                        state_l1  <= ST_MARKER;
                    end
                end

                ST_MARKER: begin
                    if (r_sync1_l1 == 8'hFF) begin
                        if (ff_cnt_l1 < 8'd250)
                            ff_cnt_l1 <= ff_cnt_l1 + 1'b1;
                    end else if (r_sync1_l1 == 8'h00 && ff_cnt_l1 > 8'd50) begin
                        fifo_wr_en_l1   <= 1'b1;
                        fifo_wr_data_l1 <= {1'b1, 8'h00};
                        ff_cnt_l1       <= 8'd0;
                        state_l1        <= ST_DELIMITER;
                    end else begin
                        state_l1 <= ST_IDLE;
                    end
                end

                ST_DELIMITER: begin
                    phase_l1  <= 1'b0;
                    ff_cnt_l1 <= 8'd0;
                    state_l1  <= ST_ACTIVE;
                end

                ST_ACTIVE: begin
                    phase_l1 <= ~phase_l1;
                    if (phase_l1 == 1'b1) begin
                        fifo_wr_en_l1   <= 1'b1;
                        fifo_wr_data_l1 <= {1'b0, r_sync1_l1};
                    end

                    if (r_sync1_l1 == 8'hFF) begin
                        if (ff_cnt_l1 < 8'd250)
                            ff_cnt_l1 <= ff_cnt_l1 + 1'b1;
                        if (ff_cnt_l1 > 8'd50)
                            state_l1 <= ST_MARKER;
                    end else begin
                        ff_cnt_l1 <= 8'd0;
                    end
                end

                default: state_l1 <= ST_IDLE;
            endcase
        end
    end

    // Lane 1 CDC FIFO instance
    wifisdr_cdc_fifo #(
        .DATA_WIDTH(9),
        .ADDR_WIDTH(3)
    ) fifo_l1_inst (
        .wr_clk   (clk_240m),
        .wr_rst   (reset),
        .wr_en    (fifo_wr_en_l1),
        .wr_data  (fifo_wr_data_l1),
        .wr_full  (fifo_wr_full_l1),
        .rd_clk   (clk_120m),
        .rd_rst   (reset),
        .rd_en    (fifo_rd_en_l1),
        .rd_data  (fifo_rd_data_l1),
        .rd_empty (fifo_rd_empty_l1)
    );

    assign fifo_rd_en_l1 = ~fifo_rd_empty_l1;

    always @(posedge clk_120m or posedge reset) begin
        if (reset) begin
            lane1_byte  <= 8'h00;
            lane1_valid <= 1'b0;
            lane1_sync  <= 1'b0;
        end else begin
            if (~fifo_rd_empty_l1) begin
                lane1_byte  <= fifo_rd_data_l1[7:0];
                lane1_sync  <= fifo_rd_data_l1[8];
                lane1_valid <= ~fifo_rd_data_l1[8];
            end else begin
                lane1_byte  <= 8'h00;
                lane1_valid <= 1'b0;
                lane1_sync  <= 1'b0;
            end
        end
    end

endmodule
