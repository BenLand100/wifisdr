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
#include "soc/systimer_reg.h"
#include "hal/usb_serial_jtag_ll.h"
#include "driver/gpio.h"
#include "driver/uart.h"
#include "esp_rom_gpio.h"
#include "soc/gpio_sig_map.h"
#include "heap_memory_layout.h"

#define RING_MASK         (LINK_RING_PAIRS - 1u)
#define SENTINEL          0xA5C33C5Au
#define START_GUARD       512u
#define END_GUARD         1024u
#define NOT_FOUND         0xFFFFFFFFu
#define MAX_BANK_AGE_PAIRS (LINK_RING_PAIRS - 128u)

/* UART0 Registers for runtime command polling */
#define UART0_FIFO_REG       0x60000000U
#define UART0_STATUS_REG     0x6000001CU
#define UART_RXFIFO_CNT_MASK 0x000003FFU

/* Streaming, Mode, and Sequence state */
static volatile bool s_streaming_active = false;
static volatile bool s_start_requested = false;
static volatile bool s_core1_arm = false;
static volatile bool s_core1_ready = false;
static volatile capture_mode_t s_capture_mode = CAPTURE_MODE_LIVE_RADIO;
static volatile uint16_t s_static_pin_val = 0;
static volatile uint32_t s_global_seq = 0;

/* Out-of-band retune coordination flags */
static volatile bool s_retune_pending = false;
static volatile uint32_t s_pending_freq_hz = 0;
static volatile uint8_t  s_pending_gain = 0;
static volatile bool s_gain_pending = false;

/* Shared Ring State for Dual-Core Alternating Ping-Pong */
typedef struct {
    volatile uint32_t core1_ready;
    volatile uint32_t started;
    volatile uint32_t stopped;
    volatile uint32_t core1_done;
    volatile uint32_t stop_requested;

    /* Per-bank handoff state */
    volatile uint32_t busy[CAPTURE_BANKS];
    volatile uint32_t valid[CAPTURE_BANKS];
    volatile uint32_t start[CAPTURE_BANKS];
    volatile uint32_t start_probe[CAPTURE_BANKS];
    volatile uint32_t end_probe[CAPTURE_BANKS];
    volatile uint32_t epoch[CAPTURE_BANKS];

    uint32_t max_bank_age;
    uint32_t switch_settle;
    volatile uint32_t start_cycle;
    volatile uint32_t lane_auth[2];

    tx_descriptor_t tx[2] __attribute__((aligned(16)));
} capture_ring_t;

static capture_ring_t s_ring;

extern void test_simd_pack(const uint32_t *in, uint32_t *out);

typedef struct {
    uint8_t lane;
    uint32_t unit;
    uint32_t seq;
    uint32_t b;
    uint32_t first;
    uint32_t target;
    uint32_t start_time;
} debug_entry_t;
static volatile debug_entry_t s_debug_log[8];
static volatile uint32_t s_debug_idx = 0;

/* Reserve hardware capture SRAM regions: Bank 0 (0x3FCB0000), Bank 1 (0x3FCC0000), Bank 2 (0x3FCD0000) */
SOC_RESERVE_MEMORY_REGION(CAPTURE_BANK_BASE, CAPTURE_BANK_BASE + 0x30000, capture_sram);

/* Map bank_ptr directly to hardware capture SRAM buffers (Banks 0, 1, 2) */
static inline uint32_t *bank_ptr(unsigned b) {
    return (uint32_t *)(CAPTURE_BANK_BASE + (b % 3u) * 0x10000);
}

static inline void memory_barrier(void) {
    __asm__ volatile("memw" ::: "memory");
}

static inline uint32_t cpu_cycles(void) {
    uint32_t cycles;
    __asm__ volatile("rsr.ccount %0" : "=a"(cycles));
    return cycles;
}

static inline void wait_cycles(uint32_t cycles) {
    uint32_t start = cpu_cycles();
    while (cpu_cycles() - start < cycles) {}
}

static inline uint32_t timer_tick(void) {
    REG_SET_BIT(SYSTIMER_UNIT0_OP_REG, SYSTIMER_TIMER_UNIT0_UPDATE);
    while (!(REG_READ(SYSTIMER_UNIT0_OP_REG) & SYSTIMER_TIMER_UNIT0_VALUE_VALID)) {}
    return REG_READ(SYSTIMER_UNIT0_VALUE_LO_REG);
}

static void stop_writer(void) {
    REG_WRITE(DUMP_CTRL_REG, DUMP_CTRL_CIRCULAR);
    memory_barrier();
    REG_WRITE(DUMP_BANK_SELECT_REG, REG_READ(DUMP_BANK_SELECT_REG) & ~15u);
}

static inline __attribute__((always_inline)) void prepare_descriptor(unsigned lane, unsigned b, unsigned first, unsigned count, unsigned sequence) {
    tx_descriptor_t *tx = &s_ring.tx[lane];
    uint32_t *p = bank_ptr(b);
    unsigned head = (-first) & 15;
    if (head > count) head = count;
    unsigned tail = (count - head) & 15;
    unsigned bulk = count - head - tail;
    unsigned head_at = first & ~15u;
    unsigned tail_at = (first + count - tail) & RING_MASK;

    if (head) {
        for (unsigned i = 0; i < head; i++) p[head_at + i] = p[first + i];
        for (unsigned i = head; i < 16; i++) p[head_at + i] = 0;
    }
    if (tail) {
        for (unsigned i = tail; i < 16; i++) p[tail_at + i] = 0;
    }

    unsigned bulk_at = (first + head) & RING_MASK;
    unsigned before_wrap = LINK_RING_PAIRS - bulk_at;
    if (before_wrap > bulk) before_wrap = bulk;

    tx->reserved[0] = 0;
    tx->reserved[1] = 0;
    tx->sequence = sequence;
    /* layout[29:28] holds sequence % 4 for link_lane header verification */
    uint32_t bank_field = sequence & 3u;
    tx->layout = first | (count << 14) | (bank_field << 28) | ((uint32_t)LINK_VERSION << 30);
    tx->fragment[0].address = (uint32_t)(p + head_at);
    tx->fragment[0].groups = head ? 1 : 0;
    tx->fragment[1].address = (uint32_t)(p + bulk_at);
    tx->fragment[1].groups = before_wrap / 16;
    tx->fragment[2].address = (uint32_t)p;
    tx->fragment[2].groups = (bulk - before_wrap) / 16;
    tx->fragment[3].address = (uint32_t)(p + tail_at);
    tx->fragment[3].groups = tail ? 1 : 0;
    memory_barrier();
}

/* UART Response & Command Handlers */
static void send_response(const char *msg) {
    if (usb_serial_jtag_ll_txfifo_writable()) {
        usb_serial_jtag_ll_write_txfifo((const uint8_t *)msg, strlen(msg));
        usb_serial_jtag_ll_txfifo_flush();
    }
    const char *p = msg;
    while (*p) {
        while (((REG_READ(UART0_STATUS_REG) >> 16) & 0x3FF) >= 120) {}
        REG_WRITE(UART0_FIFO_REG, (uint32_t)(uint8_t)*p++);
    }
}

static void apply_static_gpio_levels(uint16_t val) {
    s_static_pin_val = val;
    link_gpio_set_mode(false);
    link_gpio_write_all(val);
}

static void handle_char(char ch) {
    static char cmd_buf[32];
    static size_t cmd_idx = 0;

    if (ch == '\n' || ch == '\r') {
        if (cmd_idx > 0) {
            cmd_buf[cmd_idx] = '\0';
            char resp[256];
            if (strcmp(cmd_buf, "PING") == 0) {
                send_response("PONG\n");
            } else if (strcmp(cmd_buf, "START") == 0) {
                stop_writer();
                s_streaming_active = false;
                s_ring.started = 0;
                s_core1_arm = false;
                s_capture_mode = CAPTURE_MODE_LIVE_RADIO;
                send_response("OK: START\n");
                s_start_requested = true;
            } else if (strcmp(cmd_buf, "STOP") == 0) {
                stop_writer();
                s_streaming_active = false;
                s_start_requested = false;
                s_ring.started = 0;
                s_ring.stop_requested = 1;
                s_core1_arm = false;
                send_response("OK: STOP\n");
            } else if (strncmp(cmd_buf, "TEST_BUS ", 9) == 0) {
                int mode = atoi(cmd_buf + 9);
                if (mode >= 0 && mode <= 4) {
                    stop_writer();
                    s_streaming_active = false;
                    s_ring.started = 0;
                    s_core1_arm = false;
                    s_capture_mode = (capture_mode_t)mode;
                    if (mode == CAPTURE_MODE_FRAMED_RAMP) {
                        for (unsigned b = 0; b < 3; b++) {
                            uint32_t *p = bank_ptr(b);
                            for (unsigned k = 0; k < LINK_RING_PAIRS; k++) {
                                uint32_t i_samp = k & 0x3FFu;
                                uint32_t q_samp = (k ^ 0x200u) & 0x3FFu;
                                p[k] = (q_samp << 10) | i_samp;
                            }
                        }
                    }
                    if (mode != CAPTURE_MODE_STANDBY) {
                        snprintf(resp, sizeof(resp), "OK: TEST_BUS %d\n", mode);
                        send_response(resp);
                        s_start_requested = true;
                    } else {
                        s_streaming_active = false;
                        s_start_requested = false;
                        s_ring.started = 0;
                        s_core1_arm = false;
                        snprintf(resp, sizeof(resp), "OK: TEST_BUS %d\n", mode);
                        send_response(resp);
                    }
                } else {
                    send_response("ERR: INVALID MODE (0..4)\n");
                }
            } else if (strncmp(cmd_buf, "SET_PINS ", 9) == 0) {
                stop_writer();
                s_capture_mode = CAPTURE_MODE_STANDBY;
                s_streaming_active = false;
                s_start_requested = false;
                s_core1_arm = false;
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
            } else if (strcmp(cmd_buf, "LOG") == 0) {
                for (uint32_t i = 0; i < s_debug_idx && i < 8; i++) {
                    snprintf(resp, sizeof(resp), "LOG %u: lane=%u unit=%lu seq=%lu b=%lu first=%lu tgt=%lu t=%lu\n",
                             (unsigned)i, (unsigned)s_debug_log[i].lane,
                             (unsigned long)s_debug_log[i].unit, (unsigned long)s_debug_log[i].seq,
                             (unsigned long)s_debug_log[i].b, (unsigned long)s_debug_log[i].first,
                             (unsigned long)s_debug_log[i].target, (unsigned long)s_debug_log[i].start_time);
                    send_response(resp);
                }
            } else if (strcmp(cmd_buf, "STATUS") == 0) {
                radio_status_t rstat;
                radio_get_status(&rstat);
                snprintf(resp, sizeof(resp),
                         "STATUS: streaming=%d mode=%d seq=%lu freq=%lu pll_hz=%lu lo_mode=%s lock=%d cap=%u win=%u..%u (len=%u) gain=%u rf_gain=0x%03X bb_gain=0x%03X pins=0x%04X\n",
                         (int)s_streaming_active, (int)s_capture_mode,
                         (unsigned long)s_global_seq,
                         (unsigned long)rstat.freq_hz,
                         (unsigned long)rstat.pll_hz,
                         (rstat.mode == RADIO_LO_5_6THS) ? "5/6" : "norm",
                         (int)rstat.is_locked,
                         (unsigned int)rstat.cap_code,
                         (unsigned int)rstat.cap_min,
                         (unsigned int)rstat.cap_max,
                         (unsigned int)rstat.cap_width,
                         (unsigned int)rstat.gain_index,
                         (unsigned int)rstat.rf_gain,
                         (unsigned int)rstat.bb_gain,
                         (unsigned int)s_static_pin_val);
                send_response(resp);
            } else if (strcmp(cmd_buf, "TEST_PACK") == 0) {
                uint32_t in_words[16] __attribute__((aligned(16)));
                for (int k = 0; k < 16; k++) {
                    uint32_t iv = (k * 10) & 0x3FFu;
                    uint32_t qv = (k * 20) & 0x3FFu;
                    in_words[k] = (qv << 10) | iv;
                }
                uint32_t out_words[10] __attribute__((aligned(16)));
                test_simd_pack(in_words, out_words);
                uint8_t *b = (uint8_t *)out_words;
                send_response("TEST_PACK_BYTES: ");
                for (int i = 0; i < 40; i++) {
                    snprintf(resp, sizeof(resp), "%02X ", b[i]);
                    send_response(resp);
                }
                send_response("\n");
            } else if (strcmp(cmd_buf, "DUMP_SRAM") == 0) {
                uint32_t *p = bank_ptr(0);
                for (int i = 0; i < 16; i++) {
                    uint32_t w = p[i];
                    int iv = (int)((w & 0x3FFu) ^ 0x200u) - 512;
                    int qv = (int)(((w >> 10) & 0x3FFu) ^ 0x200u) - 512;
                    snprintf(resp, sizeof(resp), "SRAM[%d]=0x%08lX I=%d Q=%d\n", i, (unsigned long)w, iv, qv);
                    send_response(resp);
                }
            } else if (strncmp(cmd_buf, "SET_DRV ", 8) == 0) {
                int drv = atoi(cmd_buf + 8) & 3;
                static const uint8_t pins[16] = {4,5,6,7,15,16,17,18, 3,46,9,10,11,12,13,14};
                for (int i = 0; i < 16; i++) {
                    gpio_set_drive_capability((gpio_num_t)pins[i], (gpio_drive_cap_t)drv);
                }
                snprintf(resp, sizeof(resp), "OK: SET_DRV %d\n", drv);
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

static void poll_uart_commands(void) {
    if (!s_streaming_active) {
        while (usb_serial_jtag_ll_rxfifo_data_available()) {
            uint8_t ch = 0;
            if (usb_serial_jtag_ll_read_rxfifo(&ch, 1) > 0) {
                handle_char((char)ch);
            }
        }
    }
    uint32_t status = REG_READ(UART0_STATUS_REG);
    uint32_t rx_cnt = status & UART_RXFIFO_CNT_MASK;
    while (rx_cnt-- > 0) {
        char ch = (char)(REG_READ(UART0_FIFO_REG) & 0xFF);
        handle_char(ch);
    }
}

void capture_init(void) {
    memset((void *)&s_ring, 0, sizeof(s_ring));
    s_ring.max_bank_age = MAX_BANK_AGE_PAIRS / 5u; // 80 MSPS default
    s_ring.switch_settle = 48u;

    for (unsigned b = 0; b < 3; b++) {
        uint32_t *p = bank_ptr(b);
        for (unsigned k = 0; k < LINK_RING_PAIRS; k++) {
            uint32_t i_samp = k & 0x3FFu;
            uint32_t q_samp = (k ^ 0x200u) & 0x3FFu;
            p[k] = (q_samp << 10) | i_samp;
        }
    }

    s_streaming_active = false;
    s_capture_mode = CAPTURE_MODE_LIVE_RADIO;
    s_static_pin_val = 0;
    link_gpio_set_mode(false);
    link_gpio_write_all(0);
    s_global_seq = 0;
    s_retune_pending = false;
    s_gain_pending = false;

    /* Initialize UART0 on GPIO 43 (TX) and GPIO 44 (RX) for MicroZed link */
    uart_config_t uart_config = {
        .baud_rate = 115200,
        .data_bits = UART_DATA_8_BITS,
        .parity    = UART_PARITY_DISABLE,
        .stop_bits = UART_STOP_BITS_1,
        .flow_ctrl = UART_HW_FLOWCTRL_DISABLE,
        .source_clk = UART_SCLK_DEFAULT,
    };
    uart_param_config(UART_NUM_0, &uart_config);
    uart_set_pin(UART_NUM_0, GPIO_NUM_43, GPIO_NUM_44, UART_PIN_NO_CHANGE, UART_PIN_NO_CHANGE);
    gpio_set_pull_mode(GPIO_NUM_44, GPIO_PULLUP_ONLY);
    send_response("[WiFiSDR] UART0 link initialized at 115200 baud\n");
}

void capture_set_mode(capture_mode_t mode) {
    s_capture_mode = mode;
    s_streaming_active = (mode != CAPTURE_MODE_STANDBY);
}

capture_mode_t capture_get_mode(void) {
    return s_capture_mode;
}

void capture_set_pins(uint16_t pin_val) {
    s_static_pin_val = pin_val;
}

void capture_start(void) {
    s_start_requested = true;
}

void capture_stop(void) {
    s_streaming_active = false;
    s_start_requested = false;
    s_ring.started = 0;
    s_ring.stop_requested = 1;
    s_core1_arm = false;
}

/*
 * Alternating Triple-Bank Ping-Pong Lane Execution Engine
 * Uses 3 physical 64 KiB SRAM banks (Banks 0, 1, 2: 0x3FCB0000..0x3FCDFFFF)
 * so the hardware ADC DMA writer is always in a separate bank from both
 * Core 0 and Core 1 during their 382 us overlapping SIMD transmissions.
 */
static void run_alternating_lane(unsigned lane, uint32_t base_cycle, void (*transmit)(tx_descriptor_t *)) {
    uint32_t target_cycle = base_cycle;

    uint32_t saved_ps;
    __asm__ volatile("rsil %0, 15" : "=a"(saved_ps));

    for (unsigned unit = 0; s_streaming_active; unit++) {
        unsigned sequence = unit * 2 + lane;
        unsigned my_bank = sequence % 3u;
        unsigned next_bank = (sequence + 1u) % 3u;

        if (s_capture_mode == CAPTURE_MODE_FRAMED_RAMP || s_capture_mode == CAPTURE_MODE_RAW_COUNTER) {
            if (lane == 0 && (unit & 31u) == 0) {
                poll_uart_commands();
                if (!s_streaming_active) break;
            }
            uint32_t first = (sequence * LINK_MIN_PAIRS) & (LINK_RING_PAIRS - 1);
            prepare_descriptor(lane, my_bank, first, LINK_MIN_PAIRS, sequence);

            /* Inter-lane rendezvous: wait for authorization from the other lane */
            uint32_t spin = 0;
            while (s_ring.lane_auth[lane] < sequence && s_streaming_active) {
                if (lane == 0 && (++spin & 4095u) == 0) poll_uart_commands();
                else __asm__ volatile("nop");
            }
            if (!s_streaming_active) break;

            /* Hardware pacing at 80 MSPS complex (192 µs / 46,080 CPU cycles per unit) */
            while ((int32_t)(cpu_cycles() - target_cycle) < 0 && s_streaming_active) {
                __asm__ volatile("nop");
            }
            if (!s_streaming_active) break;

            /* Authorize next unit on the opposite lane */
            s_ring.lane_auth[1 - lane] = sequence + 1;
            memory_barrier();

            if (unit < 4 && s_debug_idx < 8) {
                uint32_t idx = s_debug_idx++;
                s_debug_log[idx].lane = (uint8_t)lane;
                s_debug_log[idx].unit = unit;
                s_debug_log[idx].seq = sequence;
                s_debug_log[idx].b = my_bank;
                s_debug_log[idx].first = first;
                s_debug_log[idx].target = target_cycle - base_cycle;
                s_debug_log[idx].start_time = cpu_cycles() - base_cycle;
            }

            /* Cycle-exact SIMD transmission (takes ~91,650 cycles = 382 µs) */
            transmit(&s_ring.tx[lane]);

            s_global_seq = sequence;
            target_cycle += 92160u;
            continue;
        }

        /* Live Radio Mode */
        /* Inter-lane rendezvous: wait for authorization from the other lane */
        uint32_t spin = 0;
        while (s_ring.lane_auth[lane] < sequence && s_streaming_active) {
            if (lane == 0 && (++spin & 4095u) == 0) poll_uart_commands();
            else __asm__ volatile("nop");
        }
        if (!s_streaming_active) break;

        if (lane == 0) {
            if ((unit & 31u) == 0) {
                poll_uart_commands();
            }
            if (s_retune_pending) {
                REG_CLR_BIT(DUMP_CTRL_REG, DUMP_CTRL_RUN);
                bool ok = radio_set_frequency(s_pending_freq_hz);
                s_retune_pending = false;
                REG_SET_BIT(DUMP_CTRL_REG, DUMP_CTRL_RUN);
                s_ring.start[my_bank] = (REG_READ(DUMP_WRITE_INDEX_REG) & RING_MASK) & ~15u;
                target_cycle = cpu_cycles();
                char r_msg[64];
                snprintf(r_msg, sizeof(r_msg), "%s: FREQ %lu (locked=%d)\n",
                         ok ? "OK" : "ERR", (unsigned long)s_pending_freq_hz, (int)ok);
                send_response(r_msg);
            }
            if (s_gain_pending) {
                radio_set_gain(s_pending_gain);
                s_gain_pending = false;
                char g_msg[64];
                snprintf(g_msg, sizeof(g_msg), "OK: GAIN %u\n", (unsigned int)s_pending_gain);
                send_response(g_msg);
            }
            if (!s_streaming_active) break;
        }

        /* Enforce strict 16-sample alignment on start pointer and unit length */
        unsigned first = s_ring.start[my_bank] & ~15u;

        /* Wait until my bank has accumulated LINK_THRESHOLD_PAIRS (15360) samples */
        unsigned write_index;
        do {
            write_index = REG_READ(DUMP_WRITE_INDEX_REG) & RING_MASK;
            if (!s_streaming_active) break;
            __asm__ volatile("nop");
        } while (((write_index - first) & RING_MASK) < LINK_THRESHOLD_PAIRS);
        if (!s_streaming_active) break;

        /* Switch hardware dump engine to the next bank in the 3-bank ring */
        REG_WRITE(DUMP_BANK_SELECT_REG, (REG_READ(DUMP_BANK_SELECT_REG) & ~15u) | (1u << next_bank));
        memory_barrier();

        unsigned count = LINK_MIN_PAIRS;
        unsigned end = (first + count) & RING_MASK;

        /* Next bank starts accumulating samples from this 16-aligned end pointer */
        s_ring.start[next_bank] = end;
        memory_barrier();

        /* Authorize opposite lane for the next sequence */
        s_ring.lane_auth[1 - lane] = sequence + 1;
        memory_barrier();

        /* Prepare descriptor for my bank and transmit */
        prepare_descriptor(lane, my_bank, first, count, sequence);
        transmit(&s_ring.tx[lane]);

        s_global_seq = sequence;
        memory_barrier();
    }

    __asm__ volatile("wsr.ps %0; rsync" :: "a"(saved_ps));
}

/* Core 0 Task Run */
void capture_core0_run(void) {
    vTaskPrioritySet(NULL, configMAX_PRIORITIES - 1);
    while (1) {
        poll_uart_commands();

        if (s_retune_pending) {
            bool ok = radio_set_frequency(s_pending_freq_hz);
            s_retune_pending = false;
            char r_msg[64];
            snprintf(r_msg, sizeof(r_msg), "%s: FREQ %lu (locked=%d)\n",
                     ok ? "OK" : "ERR", (unsigned long)s_pending_freq_hz, (int)ok);
            send_response(r_msg);
        }
        if (s_gain_pending) {
            radio_set_gain(s_pending_gain);
            s_gain_pending = false;
            char g_msg[64];
            snprintf(g_msg, sizeof(g_msg), "OK: GAIN %u\n", (unsigned int)s_pending_gain);
            send_response(g_msg);
        }

        if (!s_start_requested && !s_streaming_active) {
            link_gpio_write_all(s_static_pin_val);
            vTaskDelay(pdMS_TO_TICKS(10));
            continue;
        }

        if (s_start_requested) {
            s_start_requested = false;
            s_streaming_active = true;
        }

        switch (s_capture_mode) {
            case CAPTURE_MODE_WALK_PINS: {
                static uint8_t walk_step = 0;
                uint16_t val = (walk_step < 16) ? (1u << walk_step) : ((walk_step == 16) ? 0xFFFFu : 0x0000u);
                s_static_pin_val = val;
                link_gpio_write_all(val);
                walk_step = (walk_step + 1) % 18;
                vTaskDelay(pdMS_TO_TICKS(100));
                break;
            }

            case CAPTURE_MODE_FRAMED_RAMP:
            case CAPTURE_MODE_LIVE_RADIO:
            default: {
                link_gpio_set_mode(true);
                s_ring.start[0] = 0;
                s_ring.start[1] = 0;
                s_ring.start[2] = 0;

                /* 1. Arm Core 1 and wait for it to acknowledge spinning */
                s_core1_arm = true;
                while (!s_core1_ready && s_streaming_active) {
                    vTaskDelay(pdMS_TO_TICKS(1));
                }
                if (!s_streaming_active) {
                    s_core1_arm = false;
                    break;
                }

                /* 2. Reset ring tracking and sequence authorization */
                s_ring.lane_auth[0] = 0;
                s_ring.lane_auth[1] = 0;
                s_debug_idx = 0;

                if (s_capture_mode == CAPTURE_MODE_LIVE_RADIO) {
                    REG_WRITE(DUMP_CONFIG_REG, DUMP_CONFIG_IQ);
                    REG_WRITE(DUMP_BANK_SELECT_REG, 1u); // Route to Bank 0
                    REG_WRITE(DUMP_CTRL_REG, DUMP_CTRL_CIRCULAR | DUMP_CTRL_RUN);
                    s_ring.start[0] = (REG_READ(DUMP_WRITE_INDEX_REG) & RING_MASK) & ~15u;
                }

                /* 3. Release barrier and arm synchronized start cycles */
                memory_barrier();
                s_ring.started = 1;
                memory_barrier();
                uint32_t c0_start = cpu_cycles() + 48000;

                /* 4. Launch Core 0 alternating transmission */
                run_alternating_lane(0, c0_start, transmit_lane0);

                /* 5. Clean up on stream stop */
                s_ring.started = 0;
                s_core1_arm = false;
                while (s_core1_ready) {
                    vTaskDelay(pdMS_TO_TICKS(1));
                }

                if (s_capture_mode == CAPTURE_MODE_LIVE_RADIO) {
                    stop_writer();
                }
                link_gpio_set_mode(false);
                break;
            }
        }
    }
}

/* Core 1 Task Run */
void capture_core1_run(void) {
    vTaskPrioritySet(NULL, configMAX_PRIORITIES - 1);
    while (1) {
        if (!s_core1_arm) {
            vTaskDelay(pdMS_TO_TICKS(5));
            continue;
        }

        switch (s_capture_mode) {
            case CAPTURE_MODE_WALK_PINS:
                vTaskDelay(pdMS_TO_TICKS(10));
                break;

            case CAPTURE_MODE_FRAMED_RAMP:
            case CAPTURE_MODE_LIVE_RADIO:
            default:
                s_core1_ready = true;
                memory_barrier();

                while (!s_ring.started && s_core1_arm && s_streaming_active) {
                    __asm__ volatile("nop");
                }
                uint32_t c1_start = cpu_cycles() + 48000 + 46080;
                if (!s_streaming_active || !s_core1_arm) {
                    s_core1_ready = false;
                    break;
                }

                run_alternating_lane(1, c1_start, transmit_lane1);

                s_core1_ready = false;
                while (s_core1_arm) {
                    vTaskDelay(pdMS_TO_TICKS(1));
                }
                break;
        }
    }
}
