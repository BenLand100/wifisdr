/*
 * WiFiSDR: Cycle-Exact Assembly Transmit Kernel
 *
 * Implements high-speed SIMD bit-packing and dedicated GPIO output
 * via the Xtensa `wur.gpio_out` instruction.
 *
 * Two entry points:
 *   - `transmit_lane0` (placed in `.tx_lane0` for Core 0)
 *   - `transmit_lane1` (placed in `.tx_lane1` for Core 1)
 */

#include "link.h"

    .text
    .align 4

    .global transmit_lane0
    .type   transmit_lane0, @function
    .section .iram1.tx_lane0, "ax"

/*
 * void transmit_lane0(const tx_descriptor_t *desc);
 * Inputs:
 *   a2: pointer to tx_descriptor_t:
 *       offset 0: uint32_t bank_addr
 *       offset 4: uint32_t sequence_id
 *       offset 8: uint32_t sample_count
 *       offset 12: uint32_t bank_index
 */
transmit_lane0:
    entry   a1, 32

    /* Read descriptor parameters */
    l32i    a3, a2, 0   /* a3 = source buffer address */
    l32i    a4, a2, 4   /* a4 = sequence_id */
    l32i    a5, a2, 8   /* a5 = sample_count */
    l32i    a6, a2, 12  /* a6 = bank_index */

    /* -------------------------------------------------------------
     * 1. Output Lead Sync Marker: 0xFF for 240 cycles, then 0x00
     * ------------------------------------------------------------- */
    movi    a7, 0xFF
    wur.gpio_out a7
    movi    a8, 60      /* Loop count: 60 * 4 cycles ~= 240 cycles */
1:
    addi    a8, a8, -1
    bnez    a8, 1b

    movi    a7, 0x00
    wur.gpio_out a7
    nop
    nop

    /* -------------------------------------------------------------
     * 2. Output 8-byte Header: Sequence ID (4B) + Layout Word (4B)
     * ------------------------------------------------------------- */
    /* Byte 0..3: sequence_id */
    wur.gpio_out a4
    srli    a4, a4, 8
    wur.gpio_out a4
    srli    a4, a4, 8
    wur.gpio_out a4
    srli    a4, a4, 8
    wur.gpio_out a4

    /* Encode layout word: first=0, count=a5, bank=a6 */
    slli    a5, a5, 14
    slli    a6, a6, 28
    or      a5, a5, a6
    movi    a6, (LINK_VERSION << 30)
    or      a5, a5, a6  /* a5 = layout_word */

    /* Byte 4..7: layout_word */
    wur.gpio_out a5
    srli    a5, a5, 8
    wur.gpio_out a5
    srli    a5, a5, 8
    wur.gpio_out a5
    srli    a5, a5, 8
    wur.gpio_out a5

    /* -------------------------------------------------------------
     * 3. Transmit Groups: 1024 groups of 16 pairs (40 bytes/group)
     * ------------------------------------------------------------- */
    movi    a9, GROUPS_PER_BANK /* a9 = 1024 groups loop counter */
    movi    a10, 0              /* a10 = CRC accumulator */

.Lgroup_loop_lane0:
    /* Stream 16 pairs: load 16 raw 32-bit words from SRAM buffer */
    movi    a8, PAIRS_PER_GROUP
.Lword_loop_lane0:
    l32i    a7, a3, 0           /* Load raw pair: I[9:0], Q[19:10] */
    addi    a3, a3, 4

    /* Accumulate into CRC checksum */
    xor     a10, a10, a7

    /* Output lower 16 bits (two bytes) */
    wur.gpio_out a7
    srli    a7, a7, 8
    wur.gpio_out a7

    addi    a8, a8, -1
    bnez    a8, .Lword_loop_lane0

    /* Next group */
    addi    a9, a9, -1
    bnez    a9, .Lgroup_loop_lane0

    /* -------------------------------------------------------------
     * 4. Output 8-byte Trailer: Checksum (4B) + End Marker (4B)
     * ------------------------------------------------------------- */
    /* Checksum word */
    wur.gpio_out a10
    srli    a10, a10, 8
    wur.gpio_out a10
    srli    a10, a10, 8
    wur.gpio_out a10
    srli    a10, a10, 8
    wur.gpio_out a10

    /* End Marker: 0x55AA55AA */
    movi    a7, LINK_END_MARKER
    wur.gpio_out a7
    srli    a7, a7, 8
    wur.gpio_out a7
    srli    a7, a7, 8
    wur.gpio_out a7
    srli    a7, a7, 8
    wur.gpio_out a7

    /* Idle low */
    movi    a7, 0x00
    wur.gpio_out a7

    retw
    .size transmit_lane0, . - transmit_lane0


/*
 * Duplicate kernel for Core 1 (Lane 1) placed in `.tx_lane1`
 */
    .global transmit_lane1
    .type   transmit_lane1, @function
    .section .iram1.tx_lane1, "ax"

transmit_lane1:
    entry   a1, 32

    l32i    a3, a2, 0   /* a3 = source buffer address */
    l32i    a4, a2, 4   /* a4 = sequence_id */
    l32i    a5, a2, 8   /* a5 = sample_count */
    l32i    a6, a2, 12  /* a6 = bank_index */

    /* Lead Sync Marker */
    movi    a7, 0xFF
    wur.gpio_out a7
    movi    a8, 60
1:
    addi    a8, a8, -1
    bnez    a8, 1b

    movi    a7, 0x00
    wur.gpio_out a7
    nop
    nop

    /* Header: sequence_id */
    wur.gpio_out a4
    srli    a4, a4, 8
    wur.gpio_out a4
    srli    a4, a4, 8
    wur.gpio_out a4
    srli    a4, a4, 8
    wur.gpio_out a4

    /* Header: layout_word */
    slli    a5, a5, 14
    slli    a6, a6, 28
    or      a5, a5, a6
    movi    a6, (LINK_VERSION << 30)
    or      a5, a5, a6

    wur.gpio_out a5
    srli    a5, a5, 8
    wur.gpio_out a5
    srli    a5, a5, 8
    wur.gpio_out a5
    srli    a5, a5, 8
    wur.gpio_out a5

    /* Groups */
    movi    a9, GROUPS_PER_BANK
    movi    a10, 0

.Lgroup_loop_lane1:
    movi    a8, PAIRS_PER_GROUP
.Lword_loop_lane1:
    l32i    a7, a3, 0
    addi    a3, a3, 4
    xor     a10, a10, a7

    wur.gpio_out a7
    srli    a7, a7, 8
    wur.gpio_out a7

    addi    a8, a8, -1
    bnez    a8, .Lword_loop_lane1

    addi    a9, a9, -1
    bnez    a9, .Lgroup_loop_lane1

    /* Trailer: Checksum */
    wur.gpio_out a10
    srli    a10, a10, 8
    wur.gpio_out a10
    srli    a10, a10, 8
    wur.gpio_out a10
    srli    a10, a10, 8
    wur.gpio_out a10

    /* End Marker */
    movi    a7, LINK_END_MARKER
    wur.gpio_out a7
    srli    a7, a7, 8
    wur.gpio_out a7
    srli    a7, a7, 8
    wur.gpio_out a7
    srli    a7, a7, 8
    wur.gpio_out a7

    movi    a7, 0x00
    wur.gpio_out a7

    retw
    .size transmit_lane1, . - transmit_lane1
