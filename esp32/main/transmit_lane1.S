/*
 * transmit_lane1.S: Core 1 transmit kernel (Odd units on Lane 1)
 */
#define TX_NAME transmit_lane1
#define TX_SECTION .iram1.tx_lane1
#define TX_ALIGN 4096
#include "transmit_impl.inc"
