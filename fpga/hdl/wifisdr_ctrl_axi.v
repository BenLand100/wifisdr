// ==============================================================================
// WiFiSDR AXI-Lite Control and Status Register Block
// Address Map:
//   0x00: CR (Control Register):
//         [0]   : cfg_test_mode_en (1=Synthetic Generator, 0=Live ESP32 GPIO)
//         [2:1] : cfg_test_mode_sel (00=Ramp, 01=CW Tone, 10=PRBS)
//         [15:8]: cfg_test_rate_div (Clock divider)
//         [31]  : soft_rst
//   0x04: SR (Status Register - Read Only):
//         [0]   : stat_pll_locked (MMCM 20 MHz lock status)
//         [1]   : stat_crc_mismatch (Frame integrity error flag)
//         [2]   : stat_frame_active (Frame reception active)
//   0x08: FRAME_COUNT (32-bit Read Only): Total valid received frames
//   0x0C: CURRENT_SEQ (32-bit Read Only): Sequence ID of last received frame
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_ctrl_axi #(
    parameter integer C_S_AXI_DATA_WIDTH = 32,
    parameter integer C_S_AXI_ADDR_WIDTH = 5
)(
    // AXI-Lite Slave Interface
    input  wire                              s_axi_aclk,
    input  wire                              s_axi_aresetn,
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]     s_axi_awaddr,
    input  wire [2:0]                        s_axi_awprot,
    input  wire                              s_axi_awvalid,
    output reg                               s_axi_awready,
    input  wire [C_S_AXI_DATA_WIDTH-1:0]     s_axi_wdata,
    input  wire [(C_S_AXI_DATA_WIDTH/8)-1:0] s_axi_wstrb,
    input  wire                              s_axi_wvalid,
    output reg                               s_axi_wready,
    output reg  [1:0]                        s_axi_bresp,
    output reg                               s_axi_bvalid,
    input  wire                              s_axi_bready,
    input  wire [C_S_AXI_ADDR_WIDTH-1:0]     s_axi_araddr,
    input  wire [2:0]                        s_axi_arprot,
    input  wire                              s_axi_arvalid,
    output reg                               s_axi_arready,
    output reg  [C_S_AXI_DATA_WIDTH-1:0]     s_axi_rdata,
    output reg  [1:0]                        s_axi_rresp,
    output reg                               s_axi_rvalid,
    input  wire                              s_axi_rready,

    // Core Control Outputs
    output reg                               cfg_test_mode_en,
    output reg  [1:0]                        cfg_test_mode_sel,
    output reg                               cfg_esp_rst_n,
    output reg  [7:0]                        cfg_test_rate_div,
    output reg                               cfg_soft_rst,

    // Core Status Inputs
    input  wire                              stat_pll_locked,
    input  wire                              stat_crc_mismatch,
    input  wire                              stat_frame_active,
    input  wire [31:0]                       stat_frame_count,
    input  wire [31:0]                       stat_current_seq,
    input  wire [15:0]                       raw_pins
);

    // Register 0 (Control)
    reg [31:0] reg_ctrl;

    // Write transaction handling
    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            s_axi_awready     <= 1'b0;
            s_axi_wready      <= 1'b0;
            s_axi_bvalid      <= 1'b0;
            s_axi_bresp       <= 2'b00;
            reg_ctrl          <= 32'h00000010; // Bit 4 default = 1 (ESP32 enabled / not in reset)
            cfg_test_mode_en  <= 1'b0;
            cfg_test_mode_sel <= 2'b00;
            cfg_esp_rst_n     <= 1'b1;         // Released by default
            cfg_test_rate_div <= 8'd0;
            cfg_soft_rst      <= 1'b0;
        end else begin
            // Address & Data handshakes
            if (~s_axi_awready && s_axi_awvalid && s_axi_wvalid) begin
                s_axi_awready <= 1'b1;
                s_axi_wready  <= 1'b1;
            end else begin
                s_axi_awready <= 1'b0;
                s_axi_wready  <= 1'b0;
            end

            // Write operation
            if (s_axi_awready && s_axi_wready && s_axi_awvalid && s_axi_wvalid) begin
                s_axi_bvalid <= 1'b1;
                s_axi_bresp  <= 2'b00; // OKAY

                if (s_axi_awaddr[3:2] == 2'b00) begin // 0x00: Control Register
                    if (s_axi_wstrb[0]) reg_ctrl[7:0]   <= s_axi_wdata[7:0];
                    if (s_axi_wstrb[1]) reg_ctrl[15:8]  <= s_axi_wdata[15:8];
                    if (s_axi_wstrb[2]) reg_ctrl[23:16] <= s_axi_wdata[23:16];
                    if (s_axi_wstrb[3]) reg_ctrl[31:24] <= s_axi_wdata[31:24];

                    cfg_test_mode_en  <= s_axi_wdata[0];
                    cfg_test_mode_sel <= s_axi_wdata[2:1];
                    cfg_esp_rst_n     <= s_axi_wdata[4];
                    cfg_test_rate_div <= s_axi_wdata[15:8];
                    cfg_soft_rst      <= s_axi_wdata[31];
                end
            end else if (s_axi_bready && s_axi_bvalid) begin
                s_axi_bvalid <= 1'b0;
                cfg_soft_rst <= 1'b0; // Auto-clear soft reset pulse
            end
        end
    end

    // Synchronizers for status inputs across clock domains
    (* ASYNC_REG = "TRUE" *) reg r_pll_locked_d1, r_pll_locked_d2;
    (* ASYNC_REG = "TRUE" *) reg r_crc_mismatch_d1, r_crc_mismatch_d2;
    (* ASYNC_REG = "TRUE" *) reg r_frame_active_d1, r_frame_active_d2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] r_frame_count_d1, r_frame_count_d2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] r_current_seq_d1, r_current_seq_d2;
    (* ASYNC_REG = "TRUE" *) reg [15:0] r_raw_pins_d1, r_raw_pins_d2;

    always @(posedge s_axi_aclk) begin
        r_pll_locked_d1   <= stat_pll_locked;
        r_pll_locked_d2   <= r_pll_locked_d1;
        r_crc_mismatch_d1 <= stat_crc_mismatch;
        r_crc_mismatch_d2 <= r_crc_mismatch_d1;
        r_frame_active_d1 <= stat_frame_active;
        r_frame_active_d2 <= r_frame_active_d1;
        r_frame_count_d1  <= stat_frame_count;
        r_frame_count_d2  <= r_frame_count_d1;
        r_current_seq_d1  <= stat_current_seq;
        r_current_seq_d2  <= r_current_seq_d1;
        r_raw_pins_d1     <= raw_pins;
        r_raw_pins_d2     <= r_raw_pins_d1;
    end

    // Read transaction handling
    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            s_axi_arready <= 1'b0;
            s_axi_rvalid  <= 1'b0;
            s_axi_rresp   <= 2'b00;
            s_axi_rdata   <= 32'd0;
        end else begin
            if (~s_axi_arready && s_axi_arvalid) begin
                s_axi_arready <= 1'b1;
                s_axi_rvalid  <= 1'b1;
                s_axi_rresp   <= 2'b00;

                case (s_axi_araddr[4:2])
                    3'b000: s_axi_rdata <= reg_ctrl;
                    3'b001: s_axi_rdata <= {29'd0, r_frame_active_d2, r_crc_mismatch_d2, r_pll_locked_d2};
                    3'b010: s_axi_rdata <= r_frame_count_d2;
                    3'b011: s_axi_rdata <= r_current_seq_d2;
                    3'b100: s_axi_rdata <= {16'h0000, r_raw_pins_d2}; // 0x10: Raw GPIO pins
                    default: s_axi_rdata <= 32'd0;
                endcase
            end else begin
                s_axi_arready <= 1'b0;
                if (s_axi_rready && s_axi_rvalid) begin
                    s_axi_rvalid <= 1'b0;
                end
            end
        end
    end

endmodule
