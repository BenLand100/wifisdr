#ifndef WIFISDR_CAPTURE_H
#define WIFISDR_CAPTURE_H

#include <stdint.h>
#include <stdbool.h>
#include "link.h"

#ifdef __cplusplus
extern "C" {
#endif

#define SAMPLES_PER_FRAME     16384u

typedef enum {
    CAPTURE_MODE_STANDBY     = 0,
    CAPTURE_MODE_LIVE_RADIO  = 1,
    CAPTURE_MODE_WALK_PINS   = 2,
    CAPTURE_MODE_RAW_COUNTER = 3,
    CAPTURE_MODE_FRAMED_RAMP = 4,
} capture_mode_t;

typedef struct {
    uint32_t bank_addr;
    uint32_t sequence_id;
    uint32_t sample_count;
    uint32_t bank_index;
    uint32_t crc;
} tx_descriptor_t;

/**
 * @brief Initialize capture buffers and dual-core synchronizers.
 */
void capture_init(void);

/**
 * @brief Set capture / streaming operational mode.
 */
void capture_set_mode(capture_mode_t mode);

/**
 * @brief Get current operational mode.
 */
capture_mode_t capture_get_mode(void);

/**
 * @brief Directly set physical 16-bit GPIO output lines.
 * Bit 0..7  -> Lane 0 (Core 0)
 * Bit 8..15 -> Lane 1 (Core 1)
 */
void capture_set_pins(uint16_t pin_val);

/**
 * @brief Start continuous streaming in current mode.
 */
void capture_start(void);

/**
 * @brief Stop streaming / return to standby.
 */
void capture_stop(void);

/**
 * @brief Core 0 transmit and capture loop (Lane 0 / In-phase).
 */
void capture_core0_run(void);

/**
 * @brief Core 1 transmit and capture loop (Lane 1 / Quadrature).
 */
void capture_core1_run(void);

#ifdef __cplusplus
}
#endif

#endif /* WIFISDR_CAPTURE_H */
