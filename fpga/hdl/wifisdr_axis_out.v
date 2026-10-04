// ==============================================================================
// WiFiSDR AXI4-Stream Output Stage with Backpressure Handling
//
// The ESP32 cannot be stalled, so when downstream (tready) cannot keep up
// samples must be dropped. AXI-Stream rules are honoured (tdata/tlast are held
// stable while tvalid && !tready). Policy: on overflow the remainder of the
// current frame is discarded and a single zero-data beat carrying TLAST is
// emitted as soon as the output register frees up, so the DMA always sees a
// well-formed (short) packet and later frames stay aligned to descriptors.
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_axis_out (
    input  wire        clk,
    input  wire        resetn,

    input  wire [31:0] in_data,
    input  wire        in_valid,
    input  wire        in_last,

    output reg  [31:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    input  wire        m_axis_tready,
    output reg         m_axis_tlast,

    output reg  [31:0] drop_count,   // samples discarded due to backpressure
    output reg         overflow_flag // sticky
);

    reg dropping;     // discarding the rest of the current frame
    reg pend_last;    // TLAST beat owed to downstream

    wire out_free = ~m_axis_tvalid | m_axis_tready;

    reg frame_open;   // a beat of the current frame was forwarded, TLAST not yet sent

    always @(posedge clk) begin
        if (!resetn) begin
            m_axis_tdata  <= 32'd0;
            m_axis_tvalid <= 1'b0;
            m_axis_tlast  <= 1'b0;
            drop_count    <= 32'd0;
            overflow_flag <= 1'b0;
            dropping      <= 1'b0;
            pend_last     <= 1'b0;
            frame_open    <= 1'b0;
        end else begin
            if (m_axis_tvalid && m_axis_tready)
                m_axis_tvalid <= 1'b0;

            if (pend_last && out_free) begin
                // Owed TLAST beat; a sample arriving this cycle is discarded
                m_axis_tdata  <= 32'd0;
                m_axis_tvalid <= 1'b1;
                m_axis_tlast  <= 1'b1;
                pend_last     <= 1'b0;
                dropping      <= 1'b0;
                frame_open    <= 1'b0;
                if (in_valid) begin
                    drop_count <= drop_count + 1'b1;
                    dropping   <= ~in_last;
                end
            end else if (in_valid) begin
                if (dropping || pend_last || !out_free) begin
                    drop_count    <= drop_count + 1'b1;
                    overflow_flag <= 1'b1;
                    if (in_last) begin
                        dropping   <= 1'b0;
                        frame_open <= 1'b0;
                        if (frame_open) pend_last <= 1'b1;
                    end else begin
                        dropping <= 1'b1;
                    end
                end else begin
                    m_axis_tdata  <= in_data;
                    m_axis_tvalid <= 1'b1;
                    m_axis_tlast  <= in_last;
                    frame_open    <= ~in_last;
                end
            end
        end
    end


endmodule
