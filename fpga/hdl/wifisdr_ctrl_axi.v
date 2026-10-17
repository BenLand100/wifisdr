// ==============================================================================
// WiFiSDR AXI-Lite Control and Status Register Block
// Address Map (32-bit registers, 64-byte range: 0x00 - 0x3C):
//   0x00: CR (Control Register):
//         [0]   : cfg_test_mode_en (1=Synthetic Generator, 0=Live ESP32 GPIO)
//         [2:1] : cfg_test_mode_sel (00=Ramp, 01=CW Tone, 10=PRBS)
//         [4]   : cfg_esp_rst_n (1=Release ESP32, 0=Hold in reset)
//         [5]   : cfg_esp_boot_n (1=Normal Run, 0=Bootloader / Download Mode)
//         [15:8]: cfg_test_rate_div (Clock divider)
//         [31]  : soft_rst
//   0x04: SR (Status Register - Read Only):
//         [0]   : stat_pll_locked (MMCM 20 MHz lock status)
//         [1]   : stat_crc_mismatch (Frame integrity error flag)
//         [2]   : stat_frame_active (Frame reception active)
//         [16]  : ps_busy (MMCM dynamic phase shift in progress)
//   0x08: FRAME_COUNT (32-bit Read Only): Total valid received frames
//   0x0C: CURRENT_SEQ (32-bit Read Only): Sequence ID of last received frame
//   0x10: RAW_PINS (16-bit Read Only): Live GPIO pins {Lane 1, Lane 0}
//   0x14: REORDER_DIAG (Read Only): {reorder_lost[15:0], reorder_discarded[15:0]}
//   0x18: LINK_ERRS (Read Only): {l1_framing[7:0], l0_framing[7:0], l1_csum[7:0], l0_csum[7:0]}
//   0x1C: FIFO_DIAG (Read Only): {out_overflow, 7'd0, out_drop_count[23:0]}
//   0x20: PHASE_CTRL (Read/Write):
//         W: [0] = step_pulse, [1] = inc(1)/dec(0), [2] = reset_step_counter
//         R: [15:0] = signed step counter, [16] = ps_busy
//   0x24: DATA_LATE (Read/Write):
//         [7:0]  = Lane 0 data_late mask (sample falling edge on 1)
//         [15:8] = Lane 1 data_late mask (sample falling edge on 1)
//   0x28: PIN_ERR (Read/Write):
//         W: [2:0] = pin index (0..7), [3] = lane select (0=Lane0, 1=Lane1)
//         R: 32-bit marker_bit_errors count for selected lane and pin
//   0x2C: END_ERRS (Read Only):
//         {lane1_end_marker_err[15:0], lane0_end_marker_err[15:0]}
// ==============================================================================

`timescale 1ns / 1ps

module wifisdr_ctrl_axi #(
    parameter integer C_S_AXI_DATA_WIDTH = 32,
    parameter integer C_S_AXI_ADDR_WIDTH = 6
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
    output reg                               cfg_esp_boot_n,
    output reg  [7:0]                        cfg_test_rate_div,
    output reg                               cfg_soft_rst,
    output reg  [7:0]                        cfg_decim_rate,
    output reg  [7:0]                        cfg_lane0_data_late,
    output reg  [7:0]                        cfg_lane1_data_late,
    output reg  [3:0]                        cfg_pin_err_sel,
    output reg                               cfg_subadc_en,
    output reg  [3:0]                        cfg_subadc_shift,
    output reg                               cfg_subadc_clear,

    // Dynamic Phase Shift Interface (to MMCM)
    output wire                              ps_en,
    output wire                              ps_incdec,
    input  wire                              ps_done,

    // Core Status Inputs
    input  wire                              stat_pll_locked,
    input  wire                              stat_crc_mismatch,
    input  wire                              stat_frame_active,
    input  wire [31:0]                       stat_frame_count,
    input  wire [31:0]                       stat_current_seq,
    input  wire [15:0]                       raw_pins,
    input  wire [31:0]                       stat_reorder_diag,
    input  wire [31:0]                       stat_link_errs,
    input  wire [31:0]                       stat_fifo_diag,
    input  wire [31:0]                       stat_pin_err_cnt,
    input  wire [31:0]                       stat_end_errs
);

    // Register 0 (Control)
    reg [31:0] reg_ctrl;

    // Dynamic Phase Shift Controller
    reg ps_busy;
    reg ps_en_r;
    reg ps_incdec_r;
    reg signed [15:0] ps_step_counter;

    assign ps_en     = ps_en_r;
    assign ps_incdec = ps_incdec_r;

    // Write transaction handling
    always @(posedge s_axi_aclk) begin
        if (!s_axi_aresetn) begin
            s_axi_awready       <= 1'b0;
            s_axi_wready        <= 1'b0;
            s_axi_bvalid        <= 1'b0;
            s_axi_bresp         <= 2'b00;
            reg_ctrl            <= 32'h00010030; // Bits 4 & 5 default = 1, Decim = 1 (Bypass)
            cfg_test_mode_en    <= 1'b0;
            cfg_test_mode_sel   <= 2'b00;
            cfg_esp_rst_n       <= 1'b1;         // Released by default
            cfg_esp_boot_n      <= 1'b1;         // Released by default (Normal run)
            cfg_test_rate_div   <= 8'd0;
            cfg_soft_rst        <= 1'b0;
            cfg_decim_rate      <= 8'd1;         // 1x (Bypass) default
            cfg_lane0_data_late <= 8'h00;
            cfg_lane1_data_late <= 8'hFF; // Default Lane 1 late sampling edge
            cfg_pin_err_sel     <= 4'h0;
            cfg_subadc_en       <= 1'b1;  // Enabled by default
            cfg_subadc_shift    <= 4'd9;  // Default Shift 9 (~1.16 kHz fc @ 60 MSPS)
            cfg_subadc_clear    <= 1'b0;
            ps_busy             <= 1'b0;
            ps_en_r             <= 1'b0;
            ps_incdec_r         <= 1'b0;
            ps_step_counter     <= 16'sd0;
        end else begin
            ps_en_r <= 1'b0; // Single-cycle pulse

            // Phase Shift completion tracking
            if (ps_done && ps_busy) begin
                ps_busy <= 1'b0;
                if (ps_incdec_r)
                    ps_step_counter <= ps_step_counter + 16'sd1;
                else
                    ps_step_counter <= ps_step_counter - 16'sd1;
            end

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

                case (s_axi_awaddr[5:2])
                    4'b0000: begin // 0x00: Control Register
                        if (s_axi_wstrb[0]) reg_ctrl[7:0]   <= s_axi_wdata[7:0];
                        if (s_axi_wstrb[1]) reg_ctrl[15:8]  <= s_axi_wdata[15:8];
                        if (s_axi_wstrb[2]) reg_ctrl[23:16] <= s_axi_wdata[23:16];
                        if (s_axi_wstrb[3]) reg_ctrl[31:24] <= s_axi_wdata[31:24];

                        cfg_test_mode_en  <= s_axi_wdata[0];
                        cfg_test_mode_sel <= s_axi_wdata[2:1];
                        cfg_esp_rst_n     <= s_axi_wdata[4];
                        cfg_esp_boot_n    <= s_axi_wdata[5];
                        cfg_test_rate_div <= s_axi_wdata[15:8];
                        if (s_axi_wstrb[2]) cfg_decim_rate <= s_axi_wdata[23:16];
                        cfg_soft_rst      <= s_axi_wdata[31];
                    end

                    4'b1000: begin // 0x20: Phase Shift Control
                        if (!ps_busy) begin
                            if (s_axi_wdata[2]) begin
                                ps_step_counter <= 16'sd0;
                            end else if (s_axi_wdata[0]) begin
                                ps_en_r     <= 1'b1;
                                ps_incdec_r <= s_axi_wdata[1];
                                ps_busy     <= 1'b1;
                            end
                        end
                    end

                    4'b1001: begin // 0x24: Data Late Select
                        if (s_axi_wstrb[0]) cfg_lane0_data_late <= s_axi_wdata[7:0];
                        if (s_axi_wstrb[1]) cfg_lane1_data_late <= s_axi_wdata[15:8];
                    end

                    4'b1010: begin // 0x28: Pin Error Select
                        if (s_axi_wstrb[0]) cfg_pin_err_sel <= s_axi_wdata[3:0];
                    end

                    4'b1100: begin // 0x30: Sub-ADC DC Calibration Control
                        if (s_axi_wstrb[0]) begin
                            cfg_subadc_en    <= s_axi_wdata[0];
                            cfg_subadc_clear <= s_axi_wdata[1];
                            if (s_axi_wdata[7:4] != 4'd0)
                                cfg_subadc_shift <= s_axi_wdata[7:4];
                        end
                    end

                    default: ;
                endcase
            end else if (s_axi_bready && s_axi_bvalid) begin
                s_axi_bvalid     <= 1'b0;
                cfg_soft_rst     <= 1'b0; // Auto-clear soft reset pulse
                cfg_subadc_clear <= 1'b0; // Auto-clear clear_acc pulse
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
    (* ASYNC_REG = "TRUE" *) reg [31:0] r_reorder_diag_d1, r_reorder_diag_d2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] r_link_errs_d1, r_link_errs_d2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] r_fifo_diag_d1, r_fifo_diag_d2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] r_pin_err_cnt_d1, r_pin_err_cnt_d2;
    (* ASYNC_REG = "TRUE" *) reg [31:0] r_end_errs_d1, r_end_errs_d2;

    always @(posedge s_axi_aclk) begin
        r_pll_locked_d1    <= stat_pll_locked;
        r_pll_locked_d2    <= r_pll_locked_d1;
        r_crc_mismatch_d1  <= stat_crc_mismatch;
        r_crc_mismatch_d2  <= r_crc_mismatch_d1;
        r_frame_active_d1  <= stat_frame_active;
        r_frame_active_d2  <= r_frame_active_d1;
        r_frame_count_d1   <= stat_frame_count;
        r_frame_count_d2   <= r_frame_count_d1;
        r_current_seq_d1   <= stat_current_seq;
        r_current_seq_d2   <= r_current_seq_d1;
        r_raw_pins_d1      <= raw_pins;
        r_raw_pins_d2      <= r_raw_pins_d1;
        r_reorder_diag_d1  <= stat_reorder_diag;
        r_reorder_diag_d2  <= r_reorder_diag_d1;
        r_link_errs_d1     <= stat_link_errs;
        r_link_errs_d2     <= r_link_errs_d1;
        r_fifo_diag_d1     <= stat_fifo_diag;
        r_fifo_diag_d2     <= r_fifo_diag_d1;
        r_pin_err_cnt_d1   <= stat_pin_err_cnt;
        r_pin_err_cnt_d2   <= r_pin_err_cnt_d1;
        r_end_errs_d1      <= stat_end_errs;
        r_end_errs_d2      <= r_end_errs_d1;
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

                case (s_axi_araddr[5:2])
                    4'b0000: s_axi_rdata <= reg_ctrl;                                                    // 0x00: Control
                    4'b0001: s_axi_rdata <= {15'd0, ps_busy, 13'd0, r_frame_active_d2, r_crc_mismatch_d2, r_pll_locked_d2}; // 0x04: Status
                    4'b0010: s_axi_rdata <= r_frame_count_d2;                                            // 0x08: Frame Counter
                    4'b0011: s_axi_rdata <= r_current_seq_d2;                                            // 0x0C: Sequence ID
                    4'b0100: s_axi_rdata <= {16'h0000, r_raw_pins_d2};                                   // 0x10: Raw GPIO pins
                    4'b0101: s_axi_rdata <= r_reorder_diag_d2;                                           // 0x14: Reorder {lost, discarded}
                    4'b0110: s_axi_rdata <= r_link_errs_d2;                                              // 0x18: Link errors
                    4'b0111: s_axi_rdata <= r_fifo_diag_d2;                                              // 0x1C: FIFO drop/overflow
                    4'b1000: s_axi_rdata <= {15'd0, ps_busy, ps_step_counter};                            // 0x20: Phase Control & Status
                    4'b1001: s_axi_rdata <= {16'h0000, cfg_lane1_data_late, cfg_lane0_data_late};        // 0x24: Data Late Mask
                    4'b1010: s_axi_rdata <= r_pin_err_cnt_d2;                                            // 0x28: Pin Error Count
                    4'b1011: s_axi_rdata <= r_end_errs_d2;                                               // 0x2C: End Marker Errors
                    4'b1100: s_axi_rdata <= {24'd0, cfg_subadc_shift, 2'b00, cfg_subadc_clear, cfg_subadc_en}; // 0x30: Sub-ADC DC Cal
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
