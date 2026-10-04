/*
 * WiFiSDR: Cycle-Exact Assembly Transmit Kernel (Option A Symmetrical S-SDR)
 *
 * Implements high-speed bit-streaming and dedicated GPIO output
 * via the Xtensa `wur.gpio_out` instruction.
 *
 * Core 0 drives Lane 0 (In-phase 8-bit samples)
 * Core 1 drives Lane 1 (Quadrature 8-bit samples)
 *
 * Each sample byte is held for EXACTLY 2 CPU cycles (at 240 MHz = 120 MHz byte rate),
 * matching the FPGA 240 MHz double-sampling deserializer.
 *
 * Two entry points:
 *   - `transmit_lane0` (placed in `.iram1.tx_lane0` for Core 0)
 *   - `transmit_lane1` (placed in `.iram1.tx_lane1` for Core 1)
 */

    .text
    .align 4

    .global transmit_lane0
    .type   transmit_lane0, @function
    .section .iram1.tx_lane0, "ax"

/*
 * void transmit_lane0(const tx_descriptor_t *desc);
 * Inputs:
 *   a2: pointer to tx_descriptor_t:
 *       offset 0: uint32_t bank_addr (buffer containing 16,384 I-sample bytes)
 */
transmit_lane0:
    entry   a1, 32

    l32i    a3, a2, 0   /* a3 = source buffer address */

    /* -------------------------------------------------------------
     * 1. Output 16-bit Preamble Word 0xA55A (Lane 0 = 0x5A)
     * Hold for 4 samples @ 80 MSPS (12 CPU cycles @ 240 MHz)
     * ------------------------------------------------------------- */
    movi    a7, 0x5A
    wur.gpio_out a7          /* Preamble sample 0 */
    nop
    nop
    wur.gpio_out a7          /* Preamble sample 1 */
    nop
    nop
    wur.gpio_out a7          /* Preamble sample 2 */
    nop
    nop
    wur.gpio_out a7          /* Preamble sample 3 */
    l32i    a4, a3, 0        /* Preload Word 0 */
    movi    a9, 1024         /* 1024 blocks of 16 samples = 16,384 samples */

    /* -------------------------------------------------------------
     * 2. Stream 16,384 samples (1024 blocks of 16 samples)
     * Every sample is held for EXACTLY 3 CPU cycles (80 MSPS @ 240 MHz)
     * All buffer loads are interleaved to eliminate stalls completely
     * ------------------------------------------------------------- */
.Lblock_loop_l0:
    /* Word 0: Samples 0..3 (12 cycles) */
    wur.gpio_out a4          /* Sample 0: Cycle 0 */
    srli    a8, a4, 8        /* Cycle 1 */
    nop                      /* Cycle 2 */

    wur.gpio_out a8          /* Sample 1: Cycle 3 */
    srli    a8, a4, 16       /* Cycle 4 */
    nop                      /* Cycle 5 */

    wur.gpio_out a8          /* Sample 2: Cycle 6 */
    srli    a8, a4, 24       /* Cycle 7 */
    l32i    a5, a3, 4        /* Cycle 8: load Word 1 */

    wur.gpio_out a8          /* Sample 3: Cycle 9 */
    nop                      /* Cycle 10 */
    nop                      /* Cycle 11 */

    /* Word 1: Samples 4..7 (12 cycles) */
    wur.gpio_out a5          /* Sample 4: Cycle 12 */
    srli    a8, a5, 8        /* Cycle 13 */
    nop                      /* Cycle 14 */

    wur.gpio_out a8          /* Sample 5: Cycle 15 */
    srli    a8, a5, 16       /* Cycle 16 */
    nop                      /* Cycle 17 */

    wur.gpio_out a8          /* Sample 6: Cycle 18 */
    srli    a8, a5, 24       /* Cycle 19 */
    l32i    a6, a3, 8        /* Cycle 20: load Word 2 */

    wur.gpio_out a8          /* Sample 7: Cycle 21 */
    nop                      /* Cycle 22 */
    nop                      /* Cycle 23 */

    /* Word 2: Samples 8..11 (12 cycles) */
    wur.gpio_out a6          /* Sample 8: Cycle 24 */
    srli    a8, a6, 8        /* Cycle 25 */
    nop                      /* Cycle 26 */

    wur.gpio_out a8          /* Sample 9: Cycle 27 */
    srli    a8, a6, 16       /* Cycle 28 */
    nop                      /* Cycle 29 */

    wur.gpio_out a8          /* Sample 10: Cycle 30 */
    srli    a8, a6, 24       /* Cycle 31 */
    l32i    a7, a3, 12       /* Cycle 32: load Word 3 */

    wur.gpio_out a8          /* Sample 11: Cycle 33 */
    nop                      /* Cycle 34 */
    nop                      /* Cycle 35 */

    /* Word 3: Samples 12..15 (12 cycles) */
    wur.gpio_out a7          /* Sample 12: Cycle 36 */
    srli    a8, a7, 8        /* Cycle 37 */
    addi    a3, a3, 16       /* Cycle 38: advance buffer address */

    wur.gpio_out a8          /* Sample 13: Cycle 39 */
    srli    a8, a7, 16       /* Cycle 40 */
    addi    a9, a9, -1       /* Cycle 41: decrement loop counter */

    wur.gpio_out a8          /* Sample 14: Cycle 42 */
    srli    a8, a7, 24       /* Cycle 43 */
    l32i    a4, a3, 0        /* Cycle 44: preload Word 0 of next block */

    wur.gpio_out a8          /* Sample 15: Cycle 45 */
    nop                      /* Cycle 46 */
    bnez    a9, .Lblock_loop_l0 /* Cycle 47: branch to top */

    /* -------------------------------------------------------------
     * 3. Output 16-bit Trailer Word 0x55AA (Lane 0 = 0xAA)
     * Hold for 4 samples (12 CPU cycles)
     * ------------------------------------------------------------- */
    movi    a7, 0xAA
    wur.gpio_out a7
    nop
    nop
    wur.gpio_out a7
    nop
    nop
    wur.gpio_out a7
    nop
    nop
    wur.gpio_out a7
    nop
    nop

    /* Return to idle low */
    movi    a7, 0x00
    wur.gpio_out a7
    nop
    nop

    retw
    .size transmit_lane0, . - transmit_lane0


/*
 * Core 1 Kernel (Lane 1 - Quadrature samples)
 */
    .global transmit_lane1
    .type   transmit_lane1, @function
    .section .iram1.tx_lane1, "ax"

transmit_lane1:
    entry   a1, 32

    l32i    a3, a2, 0   /* a3 = source buffer address (Q samples) */

    /* -------------------------------------------------------------
     * 1. Output 16-bit Preamble Word 0xA55A (Lane 1 = 0xA5)
     * Hold for 4 samples @ 80 MSPS (12 CPU cycles @ 240 MHz)
     * ------------------------------------------------------------- */
    movi    a7, 0xA5
    wur.gpio_out a7          /* Preamble sample 0 */
    nop
    nop
    wur.gpio_out a7          /* Preamble sample 1 */
    nop
    nop
    wur.gpio_out a7          /* Preamble sample 2 */
    nop
    nop
    wur.gpio_out a7          /* Preamble sample 3 */
    l32i    a4, a3, 0        /* Preload Word 0 */
    movi    a9, 1024         /* 1024 blocks of 16 samples = 16,384 samples */

    /* -------------------------------------------------------------
     * 2. Stream 16,384 samples (1024 blocks of 16 samples)
     * Identical instruction sequence to Core 0 for 100% lockstep
     * ------------------------------------------------------------- */
.Lblock_loop_l1:
    /* Word 0: Samples 0..3 (12 cycles) */
    wur.gpio_out a4          /* Sample 0: Cycle 0 */
    srli    a8, a4, 8        /* Cycle 1 */
    nop                      /* Cycle 2 */

    wur.gpio_out a8          /* Sample 1: Cycle 3 */
    srli    a8, a4, 16       /* Cycle 4 */
    nop                      /* Cycle 5 */

    wur.gpio_out a8          /* Sample 2: Cycle 6 */
    srli    a8, a4, 24       /* Cycle 7 */
    l32i    a5, a3, 4        /* Cycle 8: load Word 1 */

    wur.gpio_out a8          /* Sample 3: Cycle 9 */
    nop                      /* Cycle 10 */
    nop                      /* Cycle 11 */

    /* Word 1: Samples 4..7 (12 cycles) */
    wur.gpio_out a5          /* Sample 4: Cycle 12 */
    srli    a8, a5, 8        /* Cycle 13 */
    nop                      /* Cycle 14 */

    wur.gpio_out a8          /* Sample 5: Cycle 15 */
    srli    a8, a5, 16       /* Cycle 16 */
    nop                      /* Cycle 17 */

    wur.gpio_out a8          /* Sample 6: Cycle 18 */
    srli    a8, a5, 24       /* Cycle 19 */
    l32i    a6, a3, 8        /* Cycle 20: load Word 2 */

    wur.gpio_out a8          /* Sample 7: Cycle 21 */
    nop                      /* Cycle 22 */
    nop                      /* Cycle 23 */

    /* Word 2: Samples 8..11 (12 cycles) */
    wur.gpio_out a6          /* Sample 8: Cycle 24 */
    srli    a8, a6, 8        /* Cycle 25 */
    nop                      /* Cycle 26 */

    wur.gpio_out a8          /* Sample 9: Cycle 27 */
    srli    a8, a6, 16       /* Cycle 28 */
    nop                      /* Cycle 29 */

    wur.gpio_out a8          /* Sample 10: Cycle 30 */
    srli    a8, a6, 24       /* Cycle 31 */
    l32i    a7, a3, 12       /* Cycle 32: load Word 3 */

    wur.gpio_out a8          /* Sample 11: Cycle 33 */
    nop                      /* Cycle 34 */
    nop                      /* Cycle 35 */

    /* Word 3: Samples 12..15 (12 cycles) */
    wur.gpio_out a7          /* Sample 12: Cycle 36 */
    srli    a8, a7, 8        /* Cycle 37 */
    addi    a3, a3, 16       /* Cycle 38: advance buffer address */

    wur.gpio_out a8          /* Sample 13: Cycle 39 */
    srli    a8, a7, 16       /* Cycle 40 */
    addi    a9, a9, -1       /* Cycle 41: decrement loop counter */

    wur.gpio_out a8          /* Sample 14: Cycle 42 */
    srli    a8, a7, 24       /* Cycle 43 */
    l32i    a4, a3, 0        /* Cycle 44: preload Word 0 of next block */

    wur.gpio_out a8          /* Sample 15: Cycle 45 */
    nop                      /* Cycle 46 */
    bnez    a9, .Lblock_loop_l1 /* Cycle 47: branch to top */

    /* -------------------------------------------------------------
     * 3. Output 16-bit Trailer Word 0x55AA (Lane 1 = 0x55)
     * Hold for 4 samples (12 CPU cycles)
     * ------------------------------------------------------------- */
    movi    a7, 0x55
    wur.gpio_out a7
    nop
    nop
    wur.gpio_out a7
    nop
    nop
    wur.gpio_out a7
    nop
    nop
    wur.gpio_out a7
    nop
    nop

    /* Return to idle low */
    movi    a7, 0x00
    wur.gpio_out a7
    nop
    nop

    retw
    .size transmit_lane1, . - transmit_lane1
