#ifndef WIFISDR_LINK_H
#define WIFISDR_LINK_H

#ifndef __ASSEMBLER__
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif
#endif

/*
 * eSpDR Protocol Constants:
 * ESP32-S3 -> FPGA parallel link (16 GPIOs across two independent 8-bit lanes).
 *
 * Core 0 drives Lane 0 (Even sequence units from Bank 0 and Bank 2).
 * Core 1 drives Lane 1 (Odd sequence units from Bank 1 and Bank 3).
 *
 * Each group carries 16 IQ pairs packed into 40 bytes:
 *   - 32 bytes: low 16 bits of each pair
 *   - 8 bytes: high 4 bits of pairs (2k, 2k+1) in low/high nibbles
 */

#define LINK_VERSION          3u
#define LINK_PAIRS_PER_SECOND 80000000u
#define LINK_END_MARKER       0xA5FAA96Du
#define LINK_RING_PAIRS       16384u
#define LINK_THRESHOLD_PAIRS  15360u   /* switch banks after this many pairs */
#define LINK_MIN_PAIRS        15360u
#define LINK_MAX_PAIRS        16288u   /* leaves a 96-pair gap in the ring */
#define LINK_MARKER_CYCLES    240u
#define LINK_GROUP_PAIRS      16u
#define LINK_GROUP_BYTES      40u
#define LINK_GROUP_CYCLES     95u
#define LINK_HEADER_BYTES     8u
#define LINK_TRAILER_BYTES    8u

#define CAPTURE_BANKS         4u
#define CAPTURE_BANK_BYTES    (LINK_RING_PAIRS * 4u) /* 64 KiB */
#define CAPTURE_BANK_BASE     0x3FCB0000u

/* Hardware dump engine register definitions */
#define DUMP_CTRL_REG         0x60033D5Cu
#define DUMP_WRITE_INDEX_REG  0x60033D60u
#define DUMP_CONFIG_REG       0x60033D90u
#define DUMP_BANK_SELECT_REG  0x600C101Cu
#define DUMP_CTRL_RUN         0x80000000u
#define DUMP_CTRL_CIRCULAR    0x00024000u   /* circular 16384-pair ring, IQ source 0 */
#define DUMP_CTRL_16MSPS      0x00010000u   /* dump clock 16 Msps instead of 80 */
#define DUMP_CONFIG_IQ        0x000C2040u

#ifndef __ASSEMBLER__

/* Transmit descriptor; layout is fixed by transmit_impl.inc */
typedef struct {
    uint32_t reserved[2]; /* zero: XOR masks for checksum seed and end marker */
    uint32_t sequence;
    uint32_t layout;
    struct {
        uint32_t address;
        uint32_t groups;  /* 16-pair groups in this fragment */
    } fragment[4];         /* head, contiguous bulk, wrapped bulk, tail */
} tx_descriptor_t;

#if defined(__STDC_VERSION__) && (__STDC_VERSION__ >= 201112L)
_Static_assert(sizeof(tx_descriptor_t) == 48, "transmit descriptor must be 48 bytes");
#endif

extern void transmit_lane0(tx_descriptor_t *tx);
extern void transmit_lane1(tx_descriptor_t *tx);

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
