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

/* External assembly kernels defined in transmit.S */
extern void transmit_lane0(const tx_descriptor_t *desc);
extern void transmit_lane1(const tx_descriptor_t *desc);

/* ESP32-S3 UART0 Registers for runtime command polling */
#define UART0_FIFO_REG       0x60000000U
#define UART0_STATUS_REG     0x6000001CU
#define UART_RXFIFO_CNT_MASK 0x000000FFU

/* Streaming and Sequence state */
static volatile bool s_streaming_active = false;
static volatile uint32_t s_global_seq = 0;

/* Base addresses of the 4 rotating 64 KiB buffers */
static const uint32_t s_bank_addrs[4] = {
    CAPTURE_BANK0_ADDR,
    CAPTURE_BANK1_ADDR,
    CAPTURE_BANK2_ADDR,
    CAPTURE_BANK3_ADDR
};

/* Dual-Core Barrier & Cycle-Exact Launch Synchronization */
static volatile uint32_t s_barrier_core0 = 0;
static volatile uint32_t s_barrier_core1 = 0;
static volatile uint32_t s_launch_cycle  = 0;

/* Out-of-band retune coordination flags */
static volatile bool s_retune_pending = false;
static volatile uint32_t s_pending_freq_hz = 0;
static volatile uint8_t  s_pending_gain = 0;
static volatile bool s_gain_pending = false;

static inline uint32_t get_ccount(void)
{
    uint32_t c;
    __asm__ __volatile__("rsr %0, ccount" : "=a"(c));
    return c;
}

static inline void wait_until_cycle(uint32_t target_cycle)
{
    while ((int32_t)(get_ccount() - target_cycle) < 0) {
        /* Spin until exact target cycle */
    }
}

/**
 * Cycle-Exact Barrier: Ensures Core 0 and Core 1 enter transmit.S
 * at the EXACT same processor cycle.
 */
static void sync_launch_core0(uint32_t frame_num)
{
    /* Signal Core 0 arrived at barrier */
    s_barrier_core0 = frame_num;

    /* Wait for Core 1 to arrive */
    while (s_barrier_core1 != frame_num) {
        if (!s_streaming_active) return;
    }

    /* Core 0 schedules the exact future launch cycle (+500 cycles margin) */
    uint32_t target = get_ccount() + 500;
    s_launch_cycle = target;

    /* Wait until target cycle to jump into transmit_lane0 */
    wait_until_cycle(target);
}

static void sync_launch_core1(uint32_t frame_num)
{
    /* Signal Core 1 arrived at barrier */
    s_barrier_core1 = frame_num;

    /* Wait for Core 0 to arrive and set launch cycle */
    while (s_barrier_core0 != frame_num || s_launch_cycle == 0) {
        if (!s_streaming_active) return;
    }

    uint32_t target = s_launch_cycle;

    /* Wait until exact target cycle to jump into transmit_lane1 */
    wait_until_cycle(target);
}

/**
 * Non-blocking UART Command Parser (serviced strictly outside transmit loop)
 */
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
                if (strcmp(cmd_buf, "START") == 0) {
                    s_streaming_active = true;
                } else if (strcmp(cmd_buf, "STOP") == 0) {
                    s_streaming_active = false;
                } else if (strncmp(cmd_buf, "FREQ ", 5) == 0) {
                    s_pending_freq_hz = (uint32_t)strtoul(cmd_buf + 5, NULL, 10);
                    s_retune_pending = true;
                } else if (strncmp(cmd_buf, "GAIN ", 5) == 0) {
                    s_pending_gain = (uint8_t)strtoul(cmd_buf + 5, NULL, 10);
                    s_gain_pending = true;
                }
                cmd_idx = 0;
            }
        } else if (cmd_idx < sizeof(cmd_buf) - 1) {
            cmd_buf[cmd_idx++] = ch;
        }
    }
}

void capture_init(void)
{
    for (int b = 0; b < 4; ++b) {
        memset((void *)s_bank_addrs[b], 0, 1024);
    }
    s_streaming_active = false; /* Boot up in STANDBY (off) state */
    s_global_seq = 0;
    s_barrier_core0 = 0;
    s_barrier_core1 = 0;
    s_launch_cycle = 0;
    s_retune_pending = false;
    s_gain_pending = false;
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
 * Services Lane 0 in cycle-exact lockstep with Core 1
 */
void capture_core0_run(void)
{
    tx_descriptor_t desc;
    uint32_t frame_idx = 1;

    while (1) {
        /* In standby, poll UART and wait for START command from MicroZed host */
        while (!s_streaming_active) {
            poll_uart_commands();
        }

        /* 1. Poll UART for inbound commands from host */
        poll_uart_commands();

        /* 2. Coordinated Retune: If command received, execute while Core 1 waits */
        if (s_retune_pending) {
            radio_set_frequency(s_pending_freq_hz);
            s_retune_pending = false;
        }
        if (s_gain_pending) {
            radio_set_gain(s_pending_gain);
            s_gain_pending = false;
        }

        if (!s_streaming_active) continue;

        /* 3. Prepare Descriptor */
        desc.bank_addr = s_bank_addrs[0];
        desc.sequence_id = s_global_seq;
        desc.sample_count = SAMPLES_PER_BANK;
        desc.bank_index = 0;

        /* 4. Rendezvous with Core 1 and release on exact same clock cycle */
        sync_launch_core0(frame_idx);
        if (!s_streaming_active) continue;

        /* 5. Transmit Lane 0 (240 MHz cycle-accurate assembly loop) */
        transmit_lane0(&desc);

        /* Increment frame sequence */
        s_global_seq++;
        frame_idx++;
    }
}

/*
 * Core 1 Execution Loop:
 * Services Lane 1 in cycle-exact lockstep with Core 0
 */
void capture_core1_run(void)
{
    tx_descriptor_t desc;
    uint32_t frame_idx = 1;

    while (1) {
        /* Wait while streaming is paused / in standby */
        while (!s_streaming_active) {
            // spin wait in low-power idle
        }

        /* Wait if Core 0 is servicing a retune event */
        while (s_retune_pending && s_streaming_active) {
            // spin until Core 0 finishes retuning radio PLL
        }

        if (!s_streaming_active) continue;

        /* Prepare Descriptor */
        desc.bank_addr = s_bank_addrs[1];
        desc.sequence_id = s_global_seq;
        desc.sample_count = SAMPLES_PER_BANK;
        desc.bank_index = 1;

        /* Rendezvous with Core 0 and release on exact same clock cycle */
        sync_launch_core1(frame_idx);
        if (!s_streaming_active) continue;

        /* Transmit Lane 1 (240 MHz cycle-accurate assembly loop) */
        transmit_lane1(&desc);

        frame_idx++;
    }
}
