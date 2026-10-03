#include "capture.h"
#include "radio.h"
#include <string.h>
#include <stdlib.h>

#include "soc/system_reg.h"
#include "soc/syscon_reg.h"

#define REG_WRITE(addr, val)   (*(volatile uint32_t *)(addr) = (uint32_t)(val))
#define REG_READ(addr)        (*(volatile uint32_t *)(addr))
#define REG_SET_BIT(addr, bit) (*(volatile uint32_t *)(addr) |= (uint32_t)(bit))
#define REG_CLR_BIT(addr, bit) (*(volatile uint32_t *)(addr) &= ~(uint32_t)(bit))

/* ESP32-S3 UART0 Registers for runtime command polling */
#define UART0_FIFO_REG       0x60000000U
#define UART0_STATUS_REG     0x6000001CU
#define UART_RXFIFO_CNT_MASK 0x000000FFU

static void poll_uart_commands(void)
{
    static char cmd_buf[32];
    static size_t cmd_idx = 0;

    uint32_t status = REG_READ(UART0_STATUS_REG);
    uint32_t rx_cnt = status & UART_RXFIFO_CNT_MASK;

    while (rx_cnt-- > 0) {
        char ch = (char)(REG_READ(UART0_FIFO_REG) & 0xFF);
        if (ch == '\n' || ch == '\r') {
            if (cmd_idx > 0) {
                cmd_buf[cmd_idx] = '\0';
                if (strncmp(cmd_buf, "FREQ ", 5) == 0) {
                    uint32_t freq = (uint32_t)strtoul(cmd_buf + 5, NULL, 10);
                    radio_set_frequency(freq);
                } else if (strncmp(cmd_buf, "GAIN ", 5) == 0) {
                    uint8_t gain = (uint8_t)strtoul(cmd_buf + 5, NULL, 10);
                    radio_set_gain(gain);
                }
                cmd_idx = 0;
            }
        } else if (cmd_idx < sizeof(cmd_buf) - 1) {
            cmd_buf[cmd_idx++] = ch;
        }
    }
}

/* External assembly kernels defined in transmit.S */
extern void transmit_lane0(const tx_descriptor_t *desc);
extern void transmit_lane1(const tx_descriptor_t *desc);

static volatile bool s_streaming_active = false;
static volatile uint32_t s_active_bank = 0;
static volatile uint32_t s_global_seq = 0;

/* Base addresses of the 4 rotating 64 KiB buffers */
static const uint32_t s_bank_addrs[4] = {
    CAPTURE_BANK0_ADDR,
    CAPTURE_BANK1_ADDR,
    CAPTURE_BANK2_ADDR,
    CAPTURE_BANK3_ADDR
};

void capture_init(void)
{
    /* Clear buffers initially */
    for (int b = 0; b < 4; ++b) {
        memset((void *)s_bank_addrs[b], 0, 1024); // clear header area
    }
    s_streaming_active = false;
    s_active_bank = 0;
    s_global_seq = 0;
}

void capture_start(void)
{
    s_streaming_active = true;
}

void capture_stop(void)
{
    s_streaming_active = false;
}

/*
 * Core 0 Execution Loop:
 * Services Bank 0 and Bank 2, outputting on Lane 0
 */
void capture_core0_run(void)
{
    tx_descriptor_t desc;

    while (s_streaming_active) {
        /* Check for inbound tuning/gain commands from MicroZed host */
        poll_uart_commands();

        /* Core 0 services Bank 0 */
        desc.bank_addr = s_bank_addrs[0];
        desc.sequence_id = __atomic_fetch_add(&s_global_seq, 1, __ATOMIC_SEQ_CST);
        desc.sample_count = SAMPLES_PER_BANK;
        desc.bank_index = 0;
        transmit_lane0(&desc);

        if (!s_streaming_active) break;

        /* Core 0 services Bank 2 */
        desc.bank_addr = s_bank_addrs[2];
        desc.sequence_id = __atomic_fetch_add(&s_global_seq, 1, __ATOMIC_SEQ_CST);
        desc.sample_count = SAMPLES_PER_BANK;
        desc.bank_index = 2;
        transmit_lane0(&desc);
    }
}

/*
 * Core 1 Execution Loop:
 * Services Bank 1 and Bank 3, outputting on Lane 1
 */
void capture_core1_run(void)
{
    tx_descriptor_t desc;

    while (s_streaming_active) {
        /* Core 1 services Bank 1 */
        desc.bank_addr = s_bank_addrs[1];
        desc.sequence_id = __atomic_fetch_add(&s_global_seq, 1, __ATOMIC_SEQ_CST);
        desc.sample_count = SAMPLES_PER_BANK;
        desc.bank_index = 1;
        transmit_lane1(&desc);

        if (!s_streaming_active) break;

        /* Core 1 services Bank 3 */
        desc.bank_addr = s_bank_addrs[3];
        desc.sequence_id = __atomic_fetch_add(&s_global_seq, 1, __ATOMIC_SEQ_CST);
        desc.sample_count = SAMPLES_PER_BANK;
        desc.bank_index = 3;
        transmit_lane1(&desc);
    }
}
