/*
 * transmit_lane0.S: Core 0 transmit kernel (Even units on Lane 0)
 */
#define TX_NAME transmit_lane0
#define TX_SECTION .iram1.tx_lane0
#define TX_ALIGN 256
#include "transmit_impl.inc"
    /* Pad .iram1.tx_lane0 (SRAM0 Block 1) so .iram1.tx_lane1 lands at 0x40378000 (SRAM1 Block 2) */
    .space 2704

.section .iram1.test_pack, "ax", @progbits
.align 4
.global test_simd_pack
.type test_simd_pack, @function
test_simd_pack:
    entry a1, 32
    movi a10, 0x0f0
    slli a10, a10, 4
    addi a10, a10, 0x0f
    slli a5, a10, 16
    or a10, a10, a5
    ee.movi.32.q q7, a10, 0
    ee.movi.32.q q7, a10, 1
    ee.movi.32.q q7, a10, 2
    ee.movi.32.q q7, a10, 3
    ssai 4

    ee.vld.128.ip q0, a2, 16
    ee.vld.128.ip q1, a2, 16
    ee.vld.128.ip q2, a2, 16
    ee.vld.128.ip q3, a2, 16
    ee.vunzip.16 q0, q1
    ee.vunzip.16 q2, q3
    ee.vunzip.8 q1, q3
    ee.andq q1, q1, q7
    ee.vunzip.8 q1, q3
    ee.vsl.32 q3, q3
    ee.orq q1, q1, q3

    ee.movi.32.a q0, a5, 0
    s32i a5, a3, 0
    ee.movi.32.a q0, a5, 1
    s32i a5, a3, 4
    ee.movi.32.a q0, a5, 2
    s32i a5, a3, 8
    ee.movi.32.a q0, a5, 3
    s32i a5, a3, 12

    ee.movi.32.a q2, a5, 0
    s32i a5, a3, 16
    ee.movi.32.a q2, a5, 1
    s32i a5, a3, 20
    ee.movi.32.a q2, a5, 2
    s32i a5, a3, 24
    ee.movi.32.a q2, a5, 3
    s32i a5, a3, 28

    ee.movi.32.a q1, a5, 0
    s32i a5, a3, 32
    ee.movi.32.a q1, a5, 1
    s32i a5, a3, 36

    retw.n

