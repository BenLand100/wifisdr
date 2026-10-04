#ifndef WIFISDR_CAPTURE_H
#define WIFISDR_CAPTURE_H

#include <stdint.h>
#include <stdbool.h>
#include "link.h"

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Memory mapping of four 64 KiB rotating SRAM capture buffers:
 *   Bank 0: 0x3FCB0000 - 0x3FCBFFFF (Core 0)
 *   Bank 1: 0x3FCC0000 - 0x3FCCFFFF (Core 1)
 *   Bank 2: 0x3FCD0000 - 0x3FCDFFFF (Core 0)
 *   Bank 3: 0x3FCE0000 - 0x3FCEFFFF (Core 1)
 */
#define CAPTURE_BANK0_ADDR    0x3FCB0000u
#define CAPTURE_BANK1_ADDR    0x3FCC0000u
#define CAPTURE_BANK2_ADDR    0x3FCD0000u
#define CAPTURE_BANK3_ADDR    0x3FCE0000u

typedef struct {
    uint32_t bank_addr;
    uint32_t sequence_id;
    uint32_t sample_count;
    uint32_t bank_index;
} tx_descriptor_t;

/**
 * @brief Initialize the hardware sample dump engine registers.
 */
void capture_init(void);

/**
 * @brief Start the continuous baseband ADC dump stream.
 */
void capture_start(void);

/**
 * @brief Stop the baseband ADC dump stream.
 */
void capture_stop(void);

/**
 * @brief Core 0 transmit and capture loop (servicing Banks 0 & 2 on Lane 0).
 */
void capture_core0_run(void);

/**
 * @brief Core 1 transmit and capture loop (servicing Banks 1 & 3 on Lane 1).
 */
void capture_core1_run(void);

#ifdef __cplusplus
}
#endif

#endif /* WIFISDR_CAPTURE_H */
