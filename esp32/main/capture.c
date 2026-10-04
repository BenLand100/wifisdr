#include "capture.h"
#include "radio.h"
#include "link.h"
#include <string.h>
#include <stdlib.h>
#include <stdio.h>

#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#include "soc/system_reg.h"
#include "soc/syscon_reg.h"
#include "soc/soc.h"
#include "hal/usb_serial_jtag_ll.h"
#include "driver/gpio.h"

/* External assembly kernels defined in transmit.S */
extern void transmit_lane0(const tx_descriptor_t *desc);
extern void transmit_lane1(const tx_descriptor_t *desc);

/* ESP32-S3 UART0 Registers for runtime command polling */
#define UART0_FIFO_REG       0x60000000U
#define UART0_STATUS_REG     0x6000001CU
#define UART_RXFIFO_CNT_MASK 0x000000FFU

/* Streaming, Mode, and Sequence state */
static volatile bool s_streaming_active = false;
static volatile capture_mode_t s_capture_mode = CAPTURE_MODE_FRAMED_RAMP;
static volatile uint16_t s_static_pin_val = 0;
static volatile uint32_t s_global_seq = 0;

static void apply_static_gpio_levels(uint16_t val)
{
    s_static_pin_val = val;
    link_gpio_set_mode(false);
    link_gpio_write_all(val);
}

/* 4 rotating 64 KiB capture buffers allocated in internal SRAM */
static uint8_t s_capture_banks[4][64 * 1024] __attribute__((aligned(16)));

static const uint32_t s_bank_addrs[4] = {
    (uint32_t)s_capture_banks[0],
    (uint32_t)s_capture_banks[1],
    (uint32_t)s_capture_banks[2],
    (uint32_t)s_capture_banks[3]
};

/* Dual-Core Barrier & Launch Synchronization (2-Phase Rendezvous) */
static volatile uint32_t s_arrive_core0  = 0;
static volatile uint32_t s_arrive_core1  = 0;
static volatile uint32_t s_release_frame = 0;

/* Out-of-band retune coordination flags */
static volatile bool s_retune_pending = false;
static volatile uint32_t s_pending_freq_hz = 0;
static volatile uint8_t  s_pending_gain = 0;
static volatile bool s_gain_pending = false;

static inline void write_gpio_out(uint32_t val)
{
    uint32_t mask = 0xFF;
    __asm__ __volatile__("ee.wr_mask_gpio_out %0, %1" :: "r"(val), "r"(mask));
}

static void sync_launch_core0(uint32_t frame)
{
    s_arrive_core0 = frame;
    while (s_arrive_core1 != frame) {
        if (!s_streaming_active) return;
    }
    s_release_frame = frame;
}

static void sync_launch_core1(uint32_t frame)
{
    s_arrive_core1 = frame;
    while (s_release_frame != frame) {
        if (!s_streaming_active) return;
    }
}

static void send_response(const char *msg)
{
    printf("%s", msg);

    const char *p = msg;
    while (*p) {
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
                link_gpio_set_mode(true);
                s_streaming_active = true;
                send_response("OK: START\n");
            } else if (strcmp(cmd_buf, "STOP") == 0) {
                s_streaming_active = false;
                link_gpio_set_mode(false);
                link_gpio_write_all(s_static_pin_val);
                send_response("OK: STOP\n");
            } else if (strncmp(cmd_buf, "TEST_BUS ", 9) == 0) {
                int mode = atoi(cmd_buf + 9);
                if (mode >= 0 && mode <= 4) {
                    s_capture_mode = (capture_mode_t)mode;
                    s_streaming_active = (mode != CAPTURE_MODE_STANDBY);
                    snprintf(resp, sizeof(resp), "OK: TEST_BUS %d\n", mode);
                    send_response(resp);
                } else {
                    send_response("ERR: INVALID MODE (0..4)\n");
                }
            } else if (strncmp(cmd_buf, "SET_PINS ", 9) == 0) {
                s_capture_mode = CAPTURE_MODE_STANDBY;
                s_streaming_active = false;
                s_static_pin_val = (uint16_t)strtoul(cmd_buf + 9, NULL, 0);
                apply_static_gpio_levels(s_static_pin_val);
                snprintf(resp, sizeof(resp), "OK: SET_PINS 0x%04X\n", (unsigned int)s_static_pin_val);
                send_response(resp);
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
                snprintf(resp, sizeof(resp), "STATUS: streaming=%d mode=%d seq=%lu pins=0x%04X\n",
                         (int)s_streaming_active, (int)s_capture_mode,
                         (unsigned long)s_global_seq, (unsigned int)s_static_pin_val);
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

static void poll_uart_commands(void)
{
    while (usb_serial_jtag_ll_rxfifo_data_available()) {
        uint8_t ch = 0;
        if (usb_serial_jtag_ll_read_rxfifo(&ch, 1) > 0) {
            handle_char((char)ch);
        }
    }

    uint32_t status = REG_READ(UART0_STATUS_REG);
    uint32_t rx_cnt = status & UART_RXFIFO_CNT_MASK;
    while (rx_cnt-- > 0) {
        char ch = (char)(REG_READ(UART0_FIFO_REG) & 0xFF);
        handle_char(ch);
    }
}

void capture_init(void)
{
    /* Initialize monotonic ramp buffers for Option A:
     *   Bank 0 (Lane 0 / In-phase):    k & 0xFF
     *   Bank 1 (Lane 1 / Quadrature):  (k >> 8) & 0xFF
     * Together, {Bank 1, Bank 0} = k (16-bit monotonic ramp from 0 to 16,383)
     */
    for (uint32_t k = 0; k < SAMPLES_PER_FRAME; ++k) {
        s_capture_banks[0][k] = (uint8_t)(k & 0xFFu);
        s_capture_banks[1][k] = (uint8_t)((k >> 8) & 0xFFu);
        s_capture_banks[2][k] = (uint8_t)(k & 0xFFu);
        s_capture_banks[3][k] = (uint8_t)((k >> 8) & 0xFFu);
    }

    s_streaming_active = false;
    s_capture_mode = CAPTURE_MODE_FRAMED_RAMP;
    s_static_pin_val = 0;
    link_gpio_set_mode(false);
    link_gpio_write_all(0);
    s_global_seq = 0;
    s_arrive_core0 = 0;
    s_arrive_core1 = 0;
    s_release_frame = 0;
    s_retune_pending = false;
    s_gain_pending = false;
}

void capture_set_mode(capture_mode_t mode)
{
    s_capture_mode = mode;
    s_streaming_active = (mode != CAPTURE_MODE_STANDBY);
}

capture_mode_t capture_get_mode(void)
{
    return s_capture_mode;
}

void capture_set_pins(uint16_t pin_val)
{
    s_static_pin_val = pin_val;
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
 * Core 0 Execution Loop (Lane 0 / In-phase)
 */
void capture_core0_run(void)
{
    tx_descriptor_t desc;
    uint32_t frame_idx = 1;
    uint8_t walk_step = 0;

    while (1) {
        poll_uart_commands();

        if (s_retune_pending) {
            radio_set_frequency(s_pending_freq_hz);
            s_retune_pending = false;
        }
        if (s_gain_pending) {
            radio_set_gain(s_pending_gain);
            s_gain_pending = false;
        }

        if (!s_streaming_active) {
            /* Standby: maintain static pin value */
            link_gpio_write_all(s_static_pin_val);
            vTaskDelay(pdMS_TO_TICKS(10));
            continue;
        }

        switch (s_capture_mode) {
            case CAPTURE_MODE_WALK_PINS: {
                uint16_t val;
                if (walk_step < 16) {
                    val = (1u << walk_step);
                } else if (walk_step == 16) {
                    val = 0xFFFFu; // All 16 pins HIGH
                } else {
                    val = 0x0000u; // All 16 pins LOW
                }
                s_static_pin_val = val;
                write_gpio_out(val & 0xFFu);
                walk_step = (walk_step + 1) % 18;
                vTaskDelay(pdMS_TO_TICKS(100));
                break;
            }

            case CAPTURE_MODE_RAW_COUNTER: {
                /* High-speed monotonic counter */
                uint32_t cnt = 0;
                while (s_streaming_active && s_capture_mode == CAPTURE_MODE_RAW_COUNTER) {
                    write_gpio_out(cnt & 0xFFu);
                    cnt++;
                    if ((cnt & 0x3FFF) == 0) {
                        poll_uart_commands();
                    }
                }
                break;
            }

            case CAPTURE_MODE_FRAMED_RAMP:
            case CAPTURE_MODE_LIVE_RADIO:
            default: {
                /* Prepare Descriptor for Core 0 (Bank 0 / I samples) */
                desc.bank_addr = s_bank_addrs[0];
                desc.sample_count = SAMPLES_PER_FRAME;

                /* Dual-core rendezvous barrier */
                sync_launch_core0(frame_idx);
                if (!s_streaming_active) continue;

                /* Cycle-exact streaming of In-phase samples */
                transmit_lane0(&desc);

                s_global_seq++;
                frame_idx++;

                if ((frame_idx % 5000) == 0) {
                    printf("[WiFiSDR] %lu frames streamed\n", (unsigned long)frame_idx);
                }
                break;
            }
        }
    }
}

/*
 * Core 1 Execution Loop (Lane 1 / Quadrature)
 */
void capture_core1_run(void)
{
    tx_descriptor_t desc;
    uint32_t frame_idx = 1;

    while (1) {
        while (s_retune_pending && s_streaming_active) {
            // spin while Core 0 retunes RF PLL
        }

        if (!s_streaming_active) {
            vTaskDelay(pdMS_TO_TICKS(10));
            continue;
        }

        switch (s_capture_mode) {
            case CAPTURE_MODE_WALK_PINS: {
                link_gpio_write_lane1((s_static_pin_val >> 8) & 0xFFu);
                vTaskDelay(pdMS_TO_TICKS(10));
                break;
            }

            case CAPTURE_MODE_RAW_COUNTER: {
                uint32_t cnt = 0;
                while (s_streaming_active && s_capture_mode == CAPTURE_MODE_RAW_COUNTER) {
                    write_gpio_out((cnt >> 8) & 0xFFu);
                    cnt++;
                }
                break;
            }

            case CAPTURE_MODE_FRAMED_RAMP:
            case CAPTURE_MODE_LIVE_RADIO:
            default: {
                /* Prepare Descriptor for Core 1 (Bank 1 / Q samples) */
                desc.bank_addr = s_bank_addrs[1];
                desc.sample_count = SAMPLES_PER_FRAME;

                /* Dual-core rendezvous barrier */
                sync_launch_core1(frame_idx);
                if (!s_streaming_active) continue;

                /* Cycle-exact streaming of Quadrature samples */
                transmit_lane1(&desc);

                frame_idx++;
                break;
            }
        }
    }
}
