/*
 * transmit_lane0.S: Core 0 transmit kernel (Even units on Lane 0)
 */
#define TX_NAME transmit_lane0
#define TX_SECTION .iram1.tx_lane0
#include "transmit_impl.inc"
