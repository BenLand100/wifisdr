#ifndef WIFISDR_LINK_H
#define WIFISDR_LINK_H

#ifndef __ASSEMBLER__
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
#endif

/*
 * WiFiSDR: ESP32-S3 to FPGA Parallel High-Speed Link Protocol
 *
 * 16 GPIO lines form two 8-bit parallel lanes:
 *   - Lane 0: GPIO 4, 5, 6, 7, 15, 16, 17, 18 (Driven by Core 0 via `wur.gpio_out`)
 *   - Lane 1: GPIO 3, 46, 9, 10, 11, 12, 13, 14 (Driven by Core 1 via `wur.gpio_out`)
 *   - Forwarded Clock: GPIO 41 (20.000 MHz from I2S0 MCLK)
 *
 * Frame Format:
 *   1. Lead Marker: 0xFF held for LINK_MARKER_CYCLES (240 cycles = 1.0 us), then 0x00.
 *   2. Header:
 *        - sequence_id : uint32_t (Little-Endian)
 *        - layout_word : uint32_t (first_index[13:0] | count[27:14] | bank[29:28] | version[31:30])
 *   3. Payload:
 *        - Series of 16-pair SIMD packed groups (40 bytes per group).
 *        - 32 bytes: Lower 16-bits of pairs 0..15 ({Q[5:0], I[9:0]})
 *        - 8 bytes: Packed high 4-bits of pairs (2k, 2k+1) in low/high nibbles.
 *   4. Trailer:
 *        - crc32      : uint32_t (Calculated over payload)
 *        - end_marker : uint32_t (0x55AA55AA)
 */

#define LINK_VERSION          1u
#define LINK_MARKER_CYCLES    240u
#define LINK_SYNC_MARKER      0xAA55AA55u
#define LINK_END_MARKER       0x55AA55AAu

/* Dump SRAM buffers: 4 rotating banks, 64 KiB each (16,384 pairs/bank) */
#define SAMPLES_PER_BANK      16384u
#define BANK_SIZE_BYTES       (SAMPLES_PER_BANK * 4u) /* 64 KiB raw ADC words */
#define PAIRS_PER_GROUP       16u
#define PACKED_GROUP_BYTES    40u                     /* 16 pairs packed into 40 bytes */
#define GROUPS_PER_BANK       (SAMPLES_PER_BANK / PAIRS_PER_GROUP) /* 1024 groups */

/* Link layout bitfields */
#define LAYOUT_FIRST_MASK     0x00003FFFu
#define LAYOUT_FIRST_SHIFT    0u
#define LAYOUT_COUNT_MASK     0x0FFFC000u
#define LAYOUT_COUNT_SHIFT    14u
#define LAYOUT_BANK_MASK      0x30000000u
#define LAYOUT_BANK_SHIFT     28u
#define LAYOUT_VERSION_MASK   0xC0000000u
#define LAYOUT_VERSION_SHIFT  30u

#ifndef __ASSEMBLER__
static inline uint32_t link_encode_layout(uint32_t first, uint32_t count, uint32_t bank) {
    return ((first & 0x3FFFu) << LAYOUT_FIRST_SHIFT) |
           ((count & 0x3FFFu) << LAYOUT_COUNT_SHIFT) |
           ((bank  & 0x3u)    << LAYOUT_BANK_SHIFT)  |
           ((LINK_VERSION & 0x3u) << LAYOUT_VERSION_SHIFT);
}

void link_gpio_init(void);
void link_gpio_set_mode(bool dedicated);
void link_gpio_write_all(uint16_t pin_word);
void link_gpio_write_lane0(uint8_t val);
void link_gpio_write_lane1(uint8_t val);

#ifdef __cplusplus
}
#endif
#endif

#endif /* WIFISDR_LINK_H */
