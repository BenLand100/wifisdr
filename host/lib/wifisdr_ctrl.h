#ifndef WIFISDR_CTRL_H
#define WIFISDR_CTRL_H

#include "wifisdr_hw.h"
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int fd;
    volatile uint32_t *regs;
    bool is_mock;
    uint32_t mock_cr;
    uint32_t mock_sr;
    uint32_t mock_frame_cnt;
    uint32_t mock_seq_id;
} wifisdr_ctrl_t;

typedef struct {
    bool pll_locked;
    bool crc_mismatch;
    bool frame_active;
    uint32_t frame_count;
    uint32_t sequence_id;
    wifisdr_test_mode_t current_mode;
    uint8_t rate_div;
    uint16_t raw_pins;
    uint16_t reorder_lost;
    uint16_t reorder_discarded;
    uint8_t lane0_csum_err;
    uint8_t lane1_csum_err;
    uint8_t lane0_framing_err;
    uint8_t lane1_framing_err;
    bool fifo_overflow;
    uint32_t drop_count;
    int16_t phase_steps;
    bool ps_busy;
    uint8_t lane0_data_late;
    uint8_t lane1_data_late;
    uint16_t lane0_end_err;
    uint16_t lane1_end_err;
} wifisdr_diag_info_t;

/**
 * Step MMCM 240 MHz sampling clock phase (true = +14.88 ps, false = -14.88 ps).
 */
int wifisdr_ctrl_phase_step(wifisdr_ctrl_t *ctx, bool inc);

/**
 * Reset MMCM phase step counter to 0.
 */
int wifisdr_ctrl_phase_reset(wifisdr_ctrl_t *ctx);

/**
 * Set per-lane data_late edge selection mask.
 */
int wifisdr_ctrl_set_data_late(wifisdr_ctrl_t *ctx, uint8_t lane0, uint8_t lane1);

/**
 * Read marker bit error count for specific lane (0/1) and pin (0..7).
 */
int wifisdr_ctrl_get_pin_err(wifisdr_ctrl_t *ctx, unsigned lane, unsigned pin, uint32_t *err_cnt);

/**
 * Read instantaneous 16-bit physical GPIO bus state.
 * Bits 7:0 = Lane 0 (Core 0), Bits 15:8 = Lane 1 (Core 1).
 */
int wifisdr_ctrl_get_pins(wifisdr_ctrl_t *ctx, uint16_t *pins);

/**
 * Initialize WiFiSDR control interface.
 * Attempts /dev/mem or /dev/uio*, falling back to mock mode if inaccessible.
 */
int wifisdr_ctrl_init(wifisdr_ctrl_t *ctx);

/**
 * Close WiFiSDR control interface and unmap registers.
 */
void wifisdr_ctrl_close(wifisdr_ctrl_t *ctx);

/**
 * Issue a software reset pulse to the PL depacker and FIFO.
 */
int wifisdr_ctrl_reset(wifisdr_ctrl_t *ctx);

/**
 * Set streaming mode:
 *   WIFISDR_MODE_LIVE    (0): ESP32-S3 live GPIO capture
 *   WIFISDR_MODE_RAMP    (1): Monotonic test counter ramp
 *   WIFISDR_MODE_CW_TONE (2): Complex CW sinusoid
 *   WIFISDR_MODE_PRBS    (3): PRBS noise generator
 * rate_div: clock divider for test generator (0 = full speed)
 */
int wifisdr_ctrl_set_mode(wifisdr_ctrl_t *ctx, wifisdr_test_mode_t mode, uint8_t rate_div);

/**
 * Configure hardware multi-rate decimation factor (1=Bypass/80M, 2=40M, 4=20M, 8=10M, 16=5M, 32=2.5M).
 */
int wifisdr_ctrl_set_decim(wifisdr_ctrl_t *ctx, uint8_t decim);
int wifisdr_ctrl_get_decim(wifisdr_ctrl_t *ctx, uint8_t *decim);

/**
 * Read current hardware status and diagnostics.
 */
int wifisdr_ctrl_get_diag(wifisdr_ctrl_t *ctx, wifisdr_diag_info_t *info);

/**
 * Control the physical reset line (EN / CHIP_PU) on the ESP32-S3.
 * assert_reset == true  -> Pulls pin LOW (holds ESP32 in reset / button pressed)
 * assert_reset == false -> Drives pin HIGH (releases ESP32 reset / normal run)
 */
int wifisdr_ctrl_esp_reset(wifisdr_ctrl_t *ctx, bool assert_reset);

/**
 * Hardware reboot: Pulses ESP32 EN/CHIP_PU low for pulse_ms milliseconds then releases it.
 */
int wifisdr_ctrl_esp_pulse_reset(wifisdr_ctrl_t *ctx, uint32_t pulse_ms);

/**
 * Control the physical boot strapping line (GPIO 0 / BOOT) on the ESP32-S3.
 * assert_boot == true  -> Pulls pin LOW (bootloader strapping active)
 * assert_boot == false -> Drives pin HIGH (normal run / released)
 */
int wifisdr_ctrl_esp_boot(wifisdr_ctrl_t *ctx, bool assert_boot);

/**
 * Enter ROM Serial Download Bootloader:
 * Pulls GPIO 0 LOW, pulses EN LOW then HIGH, holds GPIO 0 LOW briefly, then releases GPIO 0.
 */
int wifisdr_ctrl_esp_enter_bootloader(wifisdr_ctrl_t *ctx);

#ifdef __cplusplus
}
#endif

#endif /* WIFISDR_CTRL_H */
