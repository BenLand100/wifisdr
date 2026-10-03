// ==============================================================================
// WiFiSDR Dual-Clock Asynchronous CDC FIFO
// Safe Gray-coded cross-domain FIFO for 240 MHz -> 120 MHz sample streaming
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_cdc_fifo #(
    parameter DATA_WIDTH = 9,
    parameter ADDR_WIDTH = 3   // Depth = 8
)(
    input  wire                  wr_clk,
    input  wire                  wr_rst,
    input  wire                  wr_en,
    input  wire [DATA_WIDTH-1:0] wr_data,
    output wire                  wr_full,

    input  wire                  rd_clk,
    input  wire                  rd_rst,
    input  wire                  rd_en,
    output wire [DATA_WIDTH-1:0] rd_data,
    output wire                  rd_empty
);

    localparam DEPTH = 1 << ADDR_WIDTH;

    // Memory array
    reg [DATA_WIDTH-1:0] mem [0:DEPTH-1];

    // Write domain registers
    reg [ADDR_WIDTH:0] wr_bin;
    reg [ADDR_WIDTH:0] wr_gray;
    (* ASYNC_REG = "TRUE" *) reg [ADDR_WIDTH:0] rd_gray_sync1, rd_gray_sync2;

    // Read domain registers
    reg [ADDR_WIDTH:0] rd_bin;
    reg [ADDR_WIDTH:0] rd_gray;
    (* ASYNC_REG = "TRUE" *) reg [ADDR_WIDTH:0] wr_gray_sync1, wr_gray_sync2;

    // Synchronize read pointer into write domain
    always @(posedge wr_clk or posedge wr_rst) begin
        if (wr_rst) begin
            rd_gray_sync1 <= {(ADDR_WIDTH+1){1'b0}};
            rd_gray_sync2 <= {(ADDR_WIDTH+1){1'b0}};
        end else begin
            rd_gray_sync1 <= rd_gray;
            rd_gray_sync2 <= rd_gray_sync1;
        end
    end

    // Write logic
    wire [ADDR_WIDTH:0] wr_bin_next  = wr_bin + (wr_en & ~wr_full);
    wire [ADDR_WIDTH:0] wr_gray_next = wr_bin_next ^ (wr_bin_next >> 1);

    assign wr_full = (wr_gray_next == {~rd_gray_sync2[ADDR_WIDTH:ADDR_WIDTH-1], rd_gray_sync2[ADDR_WIDTH-2:0]});

    always @(posedge wr_clk or posedge wr_rst) begin
        if (wr_rst) begin
            wr_bin  <= {(ADDR_WIDTH+1){1'b0}};
            wr_gray <= {(ADDR_WIDTH+1){1'b0}};
        end else begin
            if (wr_en && !wr_full) begin
                mem[wr_bin[ADDR_WIDTH-1:0]] <= wr_data;
                wr_bin  <= wr_bin_next;
                wr_gray <= wr_gray_next;
            end
        end
    end

    // Synchronize write pointer into read domain
    always @(posedge rd_clk or posedge rd_rst) begin
        if (rd_rst) begin
            wr_gray_sync1 <= {(ADDR_WIDTH+1){1'b0}};
            wr_gray_sync2 <= {(ADDR_WIDTH+1){1'b0}};
        end else begin
            wr_gray_sync1 <= wr_gray;
            wr_gray_sync2 <= wr_gray_sync1;
        end
    end

    // Read logic
    wire [ADDR_WIDTH:0] rd_bin_next  = rd_bin + (rd_en & ~rd_empty);
    wire [ADDR_WIDTH:0] rd_gray_next = rd_bin_next ^ (rd_bin_next >> 1);

    assign rd_empty = (rd_gray == wr_gray_sync2);
    assign rd_data  = mem[rd_bin[ADDR_WIDTH-1:0]];

    always @(posedge rd_clk or posedge rd_rst) begin
        if (rd_rst) begin
            rd_bin  <= {(ADDR_WIDTH+1){1'b0}};
            rd_gray <= {(ADDR_WIDTH+1){1'b0}};
        end else begin
            if (rd_en && !rd_empty) begin
                rd_bin  <= rd_bin_next;
                rd_gray <= rd_gray_next;
            end
        end
    end

endmodule
