// ==============================================================================
// WiFiSDR Small Synchronous FWFT FIFO (80 MHz lane elastic buffer)
// Depth 2**ADDR_WIDTH. `overflow` pulses when a write is dropped because full.
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_sfifo #(
    parameter DATA_WIDTH = 9,
    parameter ADDR_WIDTH = 4
)(
    input  wire                  clk,
    input  wire                  reset,
    input  wire                  wr_en,
    input  wire [DATA_WIDTH-1:0] wr_data,
    input  wire                  rd_en,
    output wire [DATA_WIDTH-1:0] rd_data,
    output wire                  empty,
    output reg                   overflow
);
    localparam DEPTH = 1 << ADDR_WIDTH;

    reg [DATA_WIDTH-1:0] mem [0:DEPTH-1];
    reg [ADDR_WIDTH:0]   wr_ptr, rd_ptr;

    wire full = (wr_ptr[ADDR_WIDTH] != rd_ptr[ADDR_WIDTH]) &&
                (wr_ptr[ADDR_WIDTH-1:0] == rd_ptr[ADDR_WIDTH-1:0]);
    assign empty   = (wr_ptr == rd_ptr);
    assign rd_data = mem[rd_ptr[ADDR_WIDTH-1:0]];

    always @(posedge clk) begin
        if (reset) begin
            wr_ptr   <= 0;
            rd_ptr   <= 0;
            overflow <= 1'b0;
        end else begin
            overflow <= 1'b0;
            if (wr_en) begin
                if (full) begin
                    overflow <= 1'b1;
                end else begin
                    mem[wr_ptr[ADDR_WIDTH-1:0]] <= wr_data;
                    wr_ptr <= wr_ptr + 1'b1;
                end
            end
            if (rd_en && !empty)
                rd_ptr <= rd_ptr + 1'b1;
        end
    end
endmodule
