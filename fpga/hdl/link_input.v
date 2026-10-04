`timescale 1ns / 1ps

// ==============================================================================
// WiFiSDR Link Line Capture Core
// Captures 16 physical GPIO lines using 7-Series IDDR at 240 MHz (double-data rate)
// and packs two consecutive periods into 64-bit words at 120 MHz.
// ==============================================================================

module link_input (
    input  wire [15:0] link,
    input  wire        sample_clk,      // 240 MHz
    input  wire        clk,             // 120 MHz
    input  wire        reset,           // clk domain
    input  wire        clear,           // clk domain
    input  wire        run,             // clk domain
    output wire        deskew_ready,    // clk domain
    output wire        pair_valid,
    output wire [63:0] pair,            // {later fall, later rise, earlier fall, earlier rise}
    output wire [31:0] overflow         // clk domain
);

    assign deskew_ready = 1'b1;

    wire [15:0] rise, fall;
    genvar i;
    generate
        for (i = 0; i < 16; i = i + 1) begin : lines
            wire raw;
            IBUF input_buffer (.I(link[i]), .O(raw));
            IDDR #(
                .DDR_CLK_EDGE("SAME_EDGE_PIPELINED"),
                .SRTYPE("SYNC")
            ) capture (
                .C(sample_clk),
                .CE(1'b1),
                .D(raw),
                .R(1'b0),
                .S(1'b0),
                .Q1(rise[i]),
                .Q2(fall[i])
            );
        end
    endgenerate

    // ---- Pairing of sample periods ----
    reg [31:0] sampled = 0;             // {fall, rise}
    always @(posedge sample_clk)
        sampled <= {fall, rise};

    (* ASYNC_REG = "TRUE" *) reg [1:0] run_sync = 0;
    (* ASYNC_REG = "TRUE" *) reg [1:0] clear_sync = 2'b11;
    always @(posedge sample_clk) begin
        run_sync <= {run_sync[0], run};
        clear_sync <= {clear_sync[0], clear};
    end

    reg        second = 0;
    reg        push = 0;
    reg [31:0] previous = 0;
    reg [63:0] pair_data = 0;
    always @(posedge sample_clk) begin
        push <= 0;
        if (clear_sync[1]) begin
            second <= 0;
            previous <= 0;
        end else if (run_sync[1]) begin
            previous <= sampled;
            second <= !second;
            if (second) begin
                pair_data <= {sampled, previous};
                push <= 1;
            end
        end
    end

    wire [31:0] sample_overflow;
    async_fifo #(.WIDTH(64), .ADDR_BITS(4)) sample_fifo (
        .wr_clk(sample_clk),
        .wr_reset(clear_sync[1]),
        .wr_valid(push),
        .wr_data(pair_data),
        .full(),
        .overflow(sample_overflow),
        .wr_level(),
        .rd_clk(clk),
        .rd_reset(clear),
        .rd_enable(1'b1),
        .rd_valid(pair_valid),
        .rd_data(pair),
        .empty(),
        .rd_level()
    );

    snapshot overflow_status (
        .source_clk(sample_clk),
        .source_value(sample_overflow),
        .clk(clk),
        .value(overflow)
    );

endmodule
