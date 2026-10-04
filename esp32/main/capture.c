#include "capture.h"
#include "radio.h"
#include <string.h>
#include <stdlib.h>
#include <stdio.h>

#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#include "soc/system_reg.h"
#include "soc/syscon_reg.h"

#include "soc/soc.h"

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

/* 4 rotating 64 KiB capture buffers allocated in internal SRAM */
static uint8_t s_capture_banks[4][64 * 1024] __attribute__((aligned(16)));

static const uint32_t s_bank_addrs[4] = {
    (uint32_t)s_capture_banks[0],
    (uint32_t)s_capture_banks[1],
    (uint32_t)s_capture_banks[2],
    (uint32_t)s_capture_banks[3]
};

#include "hal/usb_serial_jtag_ll.h"

/* Dual-Core Barrier & Launch Synchronization (2-Phase Rendezvous) */
static volatile uint32_t s_arrive_core0  = 0;
static volatile uint32_t s_arrive_core1  = 0;
static volatile uint32_t s_release_frame = 0;

/* Out-of-band retune coordination flags */
static volatile bool s_retune_pending = false;
static volatile uint32_t s_pending_freq_hz = 0;
static volatile uint8_t  s_pending_gain = 0;
static volatile bool s_gain_pending = false;

/**
 * Cycle-Accurate Barrier: Synchronizes Core 0 and Core 1 entry into transmit.S
 * without cross-core CCOUNT dependency (CCOUNT is per-core and non-synchronized).
 */
static void sync_launch_core0(uint32_t frame)
{
    /* Phase 1: Signal Core 0 arrived */
    s_arrive_core0 = frame;

    /* Wait for Core 1 to arrive */
    while (s_arrive_core1 != frame) {
        if (!s_streaming_active) return;
    }

    /* Phase 2: Release Core 1 for this frame */
    s_release_frame = frame;
}

static void sync_launch_core1(uint32_t frame)
{
    /* Phase 1: Signal Core 1 arrived */
    s_arrive_core1 = frame;

    /* Phase 2: Wait for Core 0 to release this frame */
    while (s_release_frame != frame) {
        if (!s_streaming_active) return;
    }
}

static void send_response(const char *msg)
{
    /* Output to USB-Serial-JTAG / console stdout */
    printf("%s", msg);

    /* Also mirror to hardware UART0 (connected to MicroZed) */
    const char *p = msg;
    while (*p) {
        /* Wait while UART0 TX FIFO has less than 8 bytes free */
        while (((REG_READ(UART0_STATUS_REG) >> 16) & 0xFF) >= 120) {}
        REG_WRITE(UART0_FIFO_REG, (uint32_t)(uint8_t)*p++);
    }
}

static void handle_char(char ch)
{
    static char cmd_buf[32];
    static size_t cmd_idx = 0;

    if (ch == '\n' || ch == '\r') {
        if (cmd_idx > 0) {
            cmd_buf[cmd_idx] = '\0';
            char resp[64];
            if (strcmp(cmd_buf, "PING") == 0) {
                send_response("PONG\n");
            } else if (strcmp(cmd_buf, "START") == 0) {
                s_streaming_active = true;
                send_response("OK: START\n");
            } else if (strcmp(cmd_buf, "STOP") == 0) {
                s_streaming_active = false;
                send_response("OK: STOP\n");
            } else if (strncmp(cmd_buf, "FREQ ", 5) == 0) {
                s_pending_freq_hz = (uint32_t)strtoul(cmd_buf + 5, NULL, 10);
                s_retune_pending = true;
                snprintf(resp, sizeof(resp), "OK: FREQ %lu\n", (unsigned long)s_pending_freq_hz);
                send_response(resp);
            } else if (strncmp(cmd_buf, "GAIN ", 5) == 0) {
                s_pending_gain = (uint8_t)strtoul(cmd_buf + 5, NULL, 10);
                s_gain_pending = true;
                snprintf(resp, sizeof(resp), "OK: GAIN %u\n", (unsigned int)s_pending_gain);
                send_response(resp);
            } else if (strcmp(cmd_buf, "STATUS") == 0) {
                snprintf(resp, sizeof(resp), "STATUS: streaming=%d seq=%lu\n",
                         (int)s_streaming_active, (unsigned long)s_global_seq);
                send_response(resp);
            } else {
                snprintf(resp, sizeof(resp), "ERR: UNKNOWN COMMAND '%s'\n", cmd_buf);
                send_response(resp);
            }
            cmd_idx = 0;
        }
    } else if (cmd_idx < sizeof(cmd_buf) - 1) {
        cmd_buf[cmd_idx++] = ch;
    }
}

/**
 * Non-blocking Command Parser (serviced from USB-Serial-JTAG & UART0)
 */
static void poll_uart_commands(void)
{
    /* 1. Poll USB-Serial-JTAG RX FIFO (native USB connection from PC) */
    while (usb_serial_jtag_ll_rxfifo_data_available()) {
        uint8_t ch = 0;
        if (usb_serial_jtag_ll_read_rxfifo(&ch, 1) > 0) {
            handle_char((char)ch);
        }
    }

    /* 2. Poll hardware UART0 FIFO (connection from MicroZed GPIO 44/43) */
    uint32_t status = REG_READ(UART0_STATUS_REG);
    uint32_t rx_cnt = status & UART_RXFIFO_CNT_MASK;
    while (rx_cnt-- > 0) {
        char ch = (char)(REG_READ(UART0_FIFO_REG) & 0xFF);
        handle_char(ch);
    }
}

void capture_init(void)
{
    for (int b = 0; b < 4; ++b) {
        memset((void *)s_bank_addrs[b], 0, 1024);
    }
    s_streaming_active = false; /* Boot up in STANDBY (off) state */
    s_global_seq = 0;
    s_arrive_core0 = 0;
    s_arrive_core1 = 0;
    s_release_frame = 0;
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
            vTaskDelay(pdMS_TO_TICKS(10));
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

        if ((frame_idx % 5000) == 0) {
            printf("[WiFiSDR] %lu frames streamed (20 MHz master clock active on GPIO 41)\n",
                   (unsigned long)frame_idx);
        }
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
            vTaskDelay(pdMS_TO_TICKS(10));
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
