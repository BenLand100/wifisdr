#define _GNU_SOURCE
#include "../lib/dma_ring.h"
#include "../lib/wifisdr_ctrl.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stdbool.h>
#include <unistd.h>
#include <signal.h>
#include <getopt.h>
#include <pthread.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <poll.h>
#include <fcntl.h>
#include <errno.h>

#if defined(__ARM_NEON) || defined(__ARM_NEON__)
#include <arm_neon.h>
#endif

#define RTL_TCP_DEFAULT_PORT 1234
#define RTL_TCP_MAGIC        0x304C5452 /* "RTL0" */
#define RTLSDR_TUNER_R820T   5
#define WIFISDR_RADIO_BASE_RATE_HZ 60000000ULL


typedef struct __attribute__((packed)) {
    char magic[4];
    uint32_t tuner_type;
    uint32_t tuner_gain_count;
} rtl_tcp_header_t;

typedef struct __attribute__((packed)) {
    uint8_t cmd;
    uint32_t param;
} rtl_tcp_cmd_t;

static volatile bool g_running = true;

static void sig_handler(int sig) {
    (void)sig;
    g_running = false;
}

typedef struct {
    int port;
    const char *bind_addr;
    bool raw16;
    int esp32_uart_fd;
    wifisdr_ctrl_t ctrl;
    dma_ring_t ring;
    uint32_t current_freq_hz;
    uint32_t current_rate_hz;
    int current_gain_tenth_db;
    pthread_mutex_t uart_mutex;

    /* Frequency tuning debouncer state */
    uint32_t target_freq_hz;
    bool freq_update_pending;
    pthread_mutex_t tune_mutex;
    pthread_cond_t tune_cond;
    pthread_t tune_th;
} server_ctx_t;

#include <termios.h>

static int open_esp32_uart(const char *dev) {
    int fd = open(dev, O_RDWR | O_NOCTTY | O_NDELAY);
    if (fd < 0) return -1;

    struct termios tty;
    if (tcgetattr(fd, &tty) != 0) {
        close(fd);
        return -1;
    }

    cfsetospeed(&tty, B115200);
    cfsetispeed(&tty, B115200);
    cfmakeraw(&tty);
    tty.c_cflag |= (CLOCAL | CREAD);
    tty.c_cc[VMIN] = 0;
    tty.c_cc[VTIME] = 1;
    if (tcsetattr(fd, TCSANOW, &tty) != 0) {
        close(fd);
        return -1;
    }
    tcflush(fd, TCIOFLUSH);
    return fd;
}

static void *esp32_uart_reader(void *arg) {
    server_ctx_t *ctx = (server_ctx_t *)arg;
    char line_buf[256];
    size_t line_idx = 0;

    while (g_running) {
        char ch;
        int n = read(ctx->esp32_uart_fd, &ch, 1);
        if (n > 0) {
            if (ch == '\n' || ch == '\r') {
                if (line_idx > 0) {
                    line_buf[line_idx] = '\0';
                    printf("[ESP32-RESP] %s\n", line_buf);
                    line_idx = 0;
                }
            } else if (line_idx < sizeof(line_buf) - 1) {
                line_buf[line_idx++] = ch;
            }
        } else {
            usleep(10000); // 10ms
        }
    }
    return NULL;
}

/* Translate tuning commands to ESP32 radio UART */
static void send_esp32_cmd(server_ctx_t *ctx, const char *cmd) {
    if (ctx->esp32_uart_fd >= 0) {
        pthread_mutex_lock(&ctx->uart_mutex);
        ssize_t r1 = write(ctx->esp32_uart_fd, cmd, strlen(cmd));
        ssize_t r2 = write(ctx->esp32_uart_fd, "\n", 1);
        (void)r1;
        (void)r2;
        pthread_mutex_unlock(&ctx->uart_mutex);
    }
    printf("[ESP32-CMD] %s\n", cmd);
}

/* Background worker thread that debounces rapid frequency tuning commands (e.g. mouse scrolling) */
static void *esp32_tuner_worker(void *arg) {
    server_ctx_t *ctx = (server_ctx_t *)arg;
    uint32_t last_applied_freq = 0;

    while (g_running) {
        uint32_t freq_to_tune = 0;
        pthread_mutex_lock(&ctx->tune_mutex);
        while (g_running && !ctx->freq_update_pending) {
            pthread_cond_wait(&ctx->tune_cond, &ctx->tune_mutex);
        }
        if (!g_running) {
            pthread_mutex_unlock(&ctx->tune_mutex);
            break;
        }

        /* Debounce window: wait until 50ms of quiet time has elapsed (scrolling settled) */
        while (g_running) {
            struct timespec ts;
            clock_gettime(CLOCK_REALTIME, &ts);
            ts.tv_nsec += 50000000; // 50 ms
            if (ts.tv_nsec >= 1000000000) {
                ts.tv_sec += 1;
                ts.tv_nsec -= 1000000000;
            }
            int rc = pthread_cond_timedwait(&ctx->tune_cond, &ctx->tune_mutex, &ts);
            if (rc == ETIMEDOUT) {
                break; // 50 ms of quiet time; scrolling settled
            }
        }

        freq_to_tune = ctx->target_freq_hz;
        ctx->freq_update_pending = false;
        pthread_mutex_unlock(&ctx->tune_mutex);

        if (freq_to_tune != last_applied_freq && freq_to_tune > 0) {
            char cmd_buf[64];
            snprintf(cmd_buf, sizeof(cmd_buf), "FREQ %u", freq_to_tune);
            send_esp32_cmd(ctx, cmd_buf);
            last_applied_freq = freq_to_tune;
            ctx->current_freq_hz = freq_to_tune;
        }
    }
    return NULL;
}

/* Standard 29-step R820T gain table (tenths of a dB, 0.0 to 49.6 dB) reported to clients */
static const int s_r820t_gains_tenth_db[29] = {
    0,    9,   14,   27,   37,   77,   87,  125,  144,  157,
  166,  197,  207,  229,  254,  280,  297,  328,  338,  364,
  372,  386,  402,  421,  434,  439,  445,  480,  496
};

/* Calibrated strictly monotonic mapping to ESP32 RF/BB front-end gain codes (0..63)
 * Empirically verified on live hardware to guarantee continuous, monotonic power scaling:
 * Step  0:  0.0 dB -> Code  9 (RMS  2.86)
 * Step  1:  0.9 dB -> Code  4 (RMS  2.93)
 * Step  2:  1.4 dB -> Code 14 (RMS  3.00)
 * Step  3:  2.7 dB -> Code 15 (RMS  3.08)
 * Step  4:  3.7 dB -> Code 11 (RMS  3.16)
 * Step  5:  7.7 dB -> Code  8 (RMS  3.30)
 * Step  6:  8.7 dB -> Code 16 (RMS  3.33)
 * Step  7: 12.5 dB -> Code 17 (RMS  3.64)
 * Step  8: 14.4 dB -> Code 19 (RMS  3.72)
 * Step  9: 15.7 dB -> Code 32 (RMS  4.38)
 * Step 10: 16.6 dB -> Code 30 (RMS  4.60)
 * Step 11: 19.7 dB -> Code 34 (RMS  4.77)
 * Step 12: 20.7 dB -> Code 20 (RMS  5.09)
 * Step 13: 22.9 dB -> Code 25 (RMS  5.19)
 * Step 14: 25.4 dB -> Code 36 (RMS  5.27)
 * Step 15: 28.0 dB -> Code 37 (RMS  5.30)
 * Step 16: 29.7 dB -> Code 23 (RMS  5.66)
 * Step 17: 32.8 dB -> Code 27 (RMS  5.78)
 * Step 18: 33.8 dB -> Code 29 (RMS  5.84)
 * Step 19: 36.4 dB -> Code 38 (RMS  6.17)
 * Step 20: 37.2 dB -> Code 42 (RMS  6.34)
 * Step 21: 38.6 dB -> Code 40 (RMS  6.69)
 * Step 22: 40.2 dB -> Code 43 (RMS  7.05)
 * Step 23: 42.1 dB -> Code 45 (RMS  7.53)
 * Step 24: 43.4 dB -> Code 46 (RMS  8.53)
 * Step 25: 43.9 dB -> Code 48 (RMS  9.68)
 * Step 26: 44.5 dB -> Code 50 (RMS 12.66)
 * Step 27: 48.0 dB -> Code 52 (RMS 17.93)
 * Step 28: 49.6 dB -> Code 63 (RMS 36.95)
 */
static const uint8_t s_r820t_to_esp_gain[29] = {
     9,   4,  14,  15,  11,   8,  16,  17,  19,  32,
    30,  34,  20,  25,  36,  37,  23,  27,  29,  38,
    42,  40,  43,  45,  46,  48,  50,  52,  63
};

static uint8_t map_tenth_db_to_esp_gain(int tenth_db) {
    if (tenth_db <= s_r820t_gains_tenth_db[0]) return s_r820t_to_esp_gain[0];
    if (tenth_db >= s_r820t_gains_tenth_db[28]) return s_r820t_to_esp_gain[28];
    int best_idx = 0;
    int min_diff = abs(tenth_db - s_r820t_gains_tenth_db[0]);
    for (int i = 1; i < 29; i++) {
        int diff = abs(tenth_db - s_r820t_gains_tenth_db[i]);
        if (diff < min_diff) {
            min_diff = diff;
            best_idx = i;
        }
    }
    return s_r820t_to_esp_gain[best_idx];
}

static void handle_client_command(server_ctx_t *ctx, uint8_t cmd, uint32_t param) {
    char cmd_buf[64];
    switch (cmd) {
        case 0x01: /* Set Center Frequency */
            printf("[rtl_tcp] Set frequency request: %u Hz (%.3f MHz)\n", param, param / 1e6);
            pthread_mutex_lock(&ctx->tune_mutex);
            ctx->target_freq_hz = param;
            ctx->freq_update_pending = true;
            pthread_cond_signal(&ctx->tune_cond);
            pthread_mutex_unlock(&ctx->tune_mutex);
            break;
        case 0x02: /* Set Sample Rate */
            ctx->current_rate_hz = param;
            printf("[rtl_tcp] Set sample rate request: %u Hz (%.3f MSPS)\n", param, param / 1e6);
            {
                uint8_t decim = 1;
                if (param > 0 && param <= WIFISDR_RADIO_BASE_RATE_HZ) {
                    uint32_t d = (uint32_t)((WIFISDR_RADIO_BASE_RATE_HZ + param / 2) / param);
                    if (d > 64) decim = 64;
                    else if (d < 1) decim = 1;
                    else decim = (uint8_t)d;
                }
                double eff_rate = (double)WIFISDR_RADIO_BASE_RATE_HZ / decim;
                printf("[rtl_tcp] Configured hardware PL decimation: %ux (Effective rate: %.3f MSPS, requested: %.3f MSPS)\n",
                       (unsigned)decim, eff_rate / 1e6, param / 1e6);
                wifisdr_ctrl_set_decim(&ctx->ctrl, decim);
            }
            break;
        case 0x03: /* Set Gain Mode (0 = Auto, 1 = Manual) */
            printf("[rtl_tcp] Set gain mode: %u (%s)\n", param, param ? "Manual" : "Auto");
            if (param == 0) {
                /* Nominal +9.7 dB gain (step 25, code 48) */
                snprintf(cmd_buf, sizeof(cmd_buf), "GAIN %u", s_r820t_to_esp_gain[25]);
                send_esp32_cmd(ctx, cmd_buf);
            }
            break;
        case 0x04: /* Set Tuner Gain (tenth-dB) */
            ctx->current_gain_tenth_db = (int)param;
            {
                uint8_t esp_code = map_tenth_db_to_esp_gain((int)param);
                printf("[rtl_tcp] Set tuner gain: %.1f dB -> ESP32 gain code %u\n",
                       (double)param / 10.0, (unsigned)esp_code);
                snprintf(cmd_buf, sizeof(cmd_buf), "GAIN %u", (unsigned)esp_code);
                send_esp32_cmd(ctx, cmd_buf);
            }
            break;
        case 0x05: /* Set Freq Correction (PPM) */
            printf("[rtl_tcp] Set frequency correction: %d ppm (ignored)\n", (int)param);
            break;
        case 0x06: /* Set IF Stage Gain */
            printf("[rtl_tcp] Set IF stage gain: stage %u, gain %u (ignored)\n",
                   (param >> 16) & 0xFFFF, param & 0xFFFF);
            break;
        case 0x07: /* Set Test Mode */
            printf("[rtl_tcp] Set test mode: %u\n", param);
            break;
        case 0x08: /* Set AGC Mode (0 = Off, 1 = On) */
            printf("[rtl_tcp] Set AGC mode: %u\n", param);
            if (param != 0) {
                snprintf(cmd_buf, sizeof(cmd_buf), "GAIN %u", s_r820t_to_esp_gain[25]);
                send_esp32_cmd(ctx, cmd_buf);
            }
            break;
        case 0x09: /* Set Direct Sampling */
            printf("[rtl_tcp] Set direct sampling: %u (not supported)\n", param);
            break;
        case 0x0A: /* Set Offset Tuning */
            printf("[rtl_tcp] Set offset tuning: %u\n", param);
            break;
        case 0x0B: /* Set RTL Xtal Freq */
            printf("[rtl_tcp] Set RTL xtal freq: %u Hz\n", param);
            break;
        case 0x0C: /* Set Tuner Xtal Freq */
            printf("[rtl_tcp] Set tuner xtal freq: %u Hz\n", param);
            break;
        case 0x0D: /* Set Tuner Gain by Index (0..28) */
            {
                uint32_t idx = (param > 28) ? 28 : param;
                uint8_t esp_code = s_r820t_to_esp_gain[idx];
                ctx->current_gain_tenth_db = s_r820t_gains_tenth_db[idx];
                printf("[rtl_tcp] Set tuner gain index: %u (%.1f dB) -> ESP32 gain code %u\n",
                       (unsigned)idx, (double)s_r820t_gains_tenth_db[idx] / 10.0, (unsigned)esp_code);
                snprintf(cmd_buf, sizeof(cmd_buf), "GAIN %u", (unsigned)esp_code);
                send_esp32_cmd(ctx, cmd_buf);
            }
            break;
        case 0x0E: /* Set Bias Tee */
            printf("[rtl_tcp] Set bias tee: %u\n", param);
            break;
        default:
            printf("[rtl_tcp] Unhandled command: 0x%02X, param: 0x%08X\n", cmd, param);
            break;
    }
}

#define TX_QUEUE_SLOTS 512

typedef struct {
    int client_fd;
    server_ctx_t *ctx;
    volatile bool client_active;

    /* Decoupled Producer-Consumer TX Ring Queue */
    uint8_t *slot_bufs;
    size_t slot_stride;
    size_t slot_len[TX_QUEUE_SLOTS];
    uint32_t head;
    uint32_t tail;
    uint32_t count;
    pthread_mutex_t mutex;
    pthread_cond_t cond_not_empty;
    pthread_cond_t cond_not_full;

    /* Atomic/shared stats updated by TX worker */
    volatile uint64_t pkts_sent;
    volatile uint64_t bytes_sent;
} client_worker_arg_t;

static void *client_cmd_worker(void *arg) {
    client_worker_arg_t *carg = (client_worker_arg_t *)arg;
    int client_fd = carg->client_fd;
    server_ctx_t *ctx = carg->ctx;
    uint8_t cmd_accum[sizeof(rtl_tcp_cmd_t)];
    size_t accum_len = 0;

    while (g_running && carg->client_active) {
        struct pollfd pfd = {.fd = client_fd, .events = POLLIN};
        int prc = poll(&pfd, 1, 50);
        if (prc < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (prc == 0) continue;
        if (pfd.revents & (POLLERR | POLLHUP | POLLNVAL)) break;

        ssize_t n = recv(client_fd, cmd_accum + accum_len, sizeof(cmd_accum) - accum_len, MSG_DONTWAIT);
        if (n <= 0) {
            if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) continue;
            break;
        }
        accum_len += (size_t)n;
        if (accum_len == sizeof(rtl_tcp_cmd_t)) {
            rtl_tcp_cmd_t pkt;
            memcpy(&pkt, cmd_accum, sizeof(pkt));
            accum_len = 0;
            uint32_t val = ntohl(pkt.param);
            handle_client_command(ctx, pkt.cmd, val);
        }
    }
    carg->client_active = false;
    pthread_mutex_lock(&carg->mutex);
    pthread_cond_broadcast(&carg->cond_not_empty);
    pthread_cond_broadcast(&carg->cond_not_full);
    pthread_mutex_unlock(&carg->mutex);
    return NULL;
}

static bool send_all(int fd, const uint8_t *data, size_t len, volatile bool *active) {
    size_t total = 0;
    int timeout_count = 0;
    while (total < len && *active && g_running) {
        ssize_t n = send(fd, data + total, len - total, MSG_NOSIGNAL);
        if (n > 0) {
            total += (size_t)n;
            timeout_count = 0;
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            struct pollfd pfd = {.fd = fd, .events = POLLOUT};
            int prc = poll(&pfd, 1, 50);
            if (prc > 0 && (pfd.revents & POLLOUT)) continue;
            if (prc == 0) {
                timeout_count++;
                if (timeout_count < 40) continue; /* Allow up to 2000ms TCP backpressure */
            }
        }
        return false;
    }
    return (total == len);
}

static void *client_tx_worker(void *arg) {
    client_worker_arg_t *carg = (client_worker_arg_t *)arg;
    int client_fd = carg->client_fd;

    while (g_running && carg->client_active) {
        pthread_mutex_lock(&carg->mutex);
        while (g_running && carg->client_active && carg->count == 0) {
            pthread_cond_wait(&carg->cond_not_empty, &carg->mutex);
        }
        if (!g_running || !carg->client_active || carg->count == 0) {
            pthread_mutex_unlock(&carg->mutex);
            break;
        }

        /* Batch send contiguous slots in the ring buffer up to 16 slots (512 KiB) */
        uint32_t tail = carg->tail;
        uint32_t avail = carg->count;
        uint32_t to_end = TX_QUEUE_SLOTS - tail;
        uint32_t batch = (avail < to_end) ? avail : to_end;
        if (batch > 16) batch = 16;

        size_t total_len = 0;
        for (uint32_t i = 0; i < batch; i++) {
            total_len += carg->slot_len[tail + i];
        }
        const uint8_t *ptr = carg->slot_bufs + (size_t)tail * carg->slot_stride;
        pthread_mutex_unlock(&carg->mutex);

        if (!send_all(client_fd, ptr, total_len, &carg->client_active)) {
            carg->client_active = false;
            pthread_mutex_lock(&carg->mutex);
            pthread_cond_broadcast(&carg->cond_not_full);
            pthread_mutex_unlock(&carg->mutex);
            break;
        }

        pthread_mutex_lock(&carg->mutex);
        carg->tail = (tail + batch) % TX_QUEUE_SLOTS;
        carg->count -= batch;
        carg->pkts_sent += batch;
        carg->bytes_sent += total_len;
        pthread_cond_broadcast(&carg->cond_not_full);
        pthread_mutex_unlock(&carg->mutex);
    }
    return NULL;
}

static inline void fast_axi_burst_copy(uint32_t * __restrict__ dst, const uint32_t * __restrict__ src, size_t num_words) {
#if defined(__arm__)
    size_t burst_words = num_words & ~7UL;
    if (burst_words > 0) {
        const uint32_t *end = src + burst_words;
        __asm__ volatile (
            "1:\n\t"
            "ldmia %[s]!, {r4-r10, r12}\n\t"
            "stmia %[d]!, {r4-r10, r12}\n\t"
            "cmp %[s], %[e]\n\t"
            "blo 1b\n\t"
            : [s] "+r" (src), [d] "+r" (dst)
            : [e] "r" (end)
            : "r4", "r5", "r6", "r7", "r8", "r9", "r10", "r12", "cc", "memory"
        );
    }
    for (size_t i = burst_words; i < num_words; i++) {
        dst[i - burst_words] = src[i - burst_words];
    }
#else
    memcpy(dst, src, num_words * sizeof(uint32_t));
#endif
}

#if defined(__ARM_NEON) || defined(__ARM_NEON__)
static inline void neon_convert_iq_8bit(uint16_t * __restrict__ out, const uint32_t * __restrict__ in, size_t n,
                                        int32_t *m_i_ptr, int32_t *m_q_ptr, int hpf_shift) {
    int32_t m_i = *m_i_ptr;
    int32_t m_q = *m_q_ptr;
    static const int16_t bias_arr[8] __attribute__((aligned(16))) = {512, 511, 512, 511, 512, 511, 512, 511};
    int16x8_t v_bias = vld1q_s16(bias_arr);
    int shift_up = 14 - hpf_shift;

    for (size_t i = 0; i < n; i += 8) {
        int16x8x2_t iq = vld2q_s16((const int16_t *)(in + i));

        int16x8_t v_mean_i = vdupq_n_s16((int16_t)((m_i + 8192) >> 14));
        int16x8_t v_mean_q = vdupq_n_s16((int16_t)((m_q + 8192) >> 14));

        int16x8_t yi = vsubq_s16(iq.val[0], v_mean_i);
        int16x8_t yq = vsubq_s16(iq.val[1], v_mean_q);

        int16x8_t vi16 = vaddq_s16(yi, v_bias);
        int16x8_t vq16 = vaddq_s16(yq, v_bias);

        uint8x8_t ui = vqrshrun_n_s16(vi16, 2);
        uint8x8_t uq = vqrshrun_n_s16(vq16, 2);

        uint8x8x2_t out_iq;
        out_iq.val[0] = ui;
        out_iq.val[1] = uq;
        vst2_u8((uint8_t *)(out + i), out_iq);

        int32x4_t si = vpaddlq_s16(yi);
        int32x2_t si2 = vadd_s32(vget_low_s32(si), vget_high_s32(si));
        int32_t sum_i = vget_lane_s32(si2, 0) + vget_lane_s32(si2, 1);

        int32x4_t sq = vpaddlq_s16(yq);
        int32x2_t sq2 = vadd_s32(vget_low_s32(sq), vget_high_s32(sq));
        int32_t sum_q = vget_lane_s32(sq2, 0) + vget_lane_s32(sq2, 1);

        if (shift_up >= 0) {
            m_i += (sum_i << shift_up);
            m_q += (sum_q << shift_up);
        } else {
            m_i += (sum_i >> (-shift_up));
            m_q += (sum_q >> (-shift_up));
        }
    }
    *m_i_ptr = m_i;
    *m_q_ptr = m_q;
}

static inline void neon_convert_iq_16bit(uint32_t * __restrict__ out, const uint32_t * __restrict__ in, size_t n,
                                         int32_t *m_i_ptr, int32_t *m_q_ptr, int hpf_shift) {
    int32_t m_i = *m_i_ptr;
    int32_t m_q = *m_q_ptr;
    int shift_up = 14 - hpf_shift;

    for (size_t i = 0; i < n; i += 8) {
        int16x8x2_t iq = vld2q_s16((const int16_t *)(in + i));

        int16x8_t v_mean_i = vdupq_n_s16((int16_t)((m_i + 8192) >> 14));
        int16x8_t v_mean_q = vdupq_n_s16((int16_t)((m_q + 8192) >> 14));

        int16x8_t yi = vsubq_s16(iq.val[0], v_mean_i);
        int16x8_t yq = vsubq_s16(iq.val[1], v_mean_q);

        int16x8x2_t out_iq;
        out_iq.val[0] = yi;
        out_iq.val[1] = yq;
        vst2q_s16((int16_t *)(out + i), out_iq);

        int32x4_t si = vpaddlq_s16(yi);
        int32x2_t si2 = vadd_s32(vget_low_s32(si), vget_high_s32(si));
        int32_t sum_i = vget_lane_s32(si2, 0) + vget_lane_s32(si2, 1);

        int32x4_t sq = vpaddlq_s16(yq);
        int32x2_t sq2 = vadd_s32(vget_low_s32(sq), vget_high_s32(sq));
        int32_t sum_q = vget_lane_s32(sq2, 0) + vget_lane_s32(sq2, 1);

        if (shift_up >= 0) {
            m_i += (sum_i << shift_up);
            m_q += (sum_q << shift_up);
        } else {
            m_i += (sum_i >> (-shift_up));
            m_q += (sum_q >> (-shift_up));
        }
    }
    *m_i_ptr = m_i;
    *m_q_ptr = m_q;
}
#endif

static void serve_client(server_ctx_t *ctx, int client_fd) {
    printf("[rtl_tcp] Client connected! Configuring socket and handshake...\n");

    /* 1. Configure socket options for high-throughput, low-latency streaming */
    int nodelay = 1;
    setsockopt(client_fd, IPPROTO_TCP, TCP_NODELAY, &nodelay, sizeof(nodelay));
    int sndbuf = 4 * 1024 * 1024; // 4 MiB TCP send buffer
    setsockopt(client_fd, SOL_SOCKET, SO_SNDBUF, &sndbuf, sizeof(sndbuf));

    /* 2. Send RTL-SDR header */
    rtl_tcp_header_t hdr;
    memcpy(hdr.magic, "RTL0", 4);
    hdr.tuner_type = htonl(RTLSDR_TUNER_R820T);
    hdr.tuner_gain_count = htonl(29);

    if (send(client_fd, &hdr, sizeof(hdr), 0) != sizeof(hdr)) {
        perror("Failed to send RTL header");
        close(client_fd);
        return;
    }

    /* Reset PL output FIFO and start DMA on demand */
    wifisdr_ctrl_reset(&ctx->ctrl);
    if (dma_ring_start(&ctx->ring) != 0) {
        fprintf(stderr, "Error: Failed to start DMA engine for client.\n");
        close(client_fd);
        return;
    }

    /* Start ESP32 radio streaming and set default reception gain */
    printf("[rtl_tcp] Streaming IQ samples to client...\n");
    send_esp32_cmd(ctx, "START");
    send_esp32_cmd(ctx, "GAIN 48");

    /* Allocate decoupled TX ring queue */
    client_worker_arg_t *carg = (client_worker_arg_t *)calloc(1, sizeof(client_worker_arg_t));
    carg->client_fd = client_fd;
    carg->ctx = ctx;
    carg->client_active = true;
    carg->slot_stride = ctx->raw16 ? WIFISDR_PACKET_SIZE : (WIFISDR_PACKET_SIZE / 2);
    carg->slot_bufs = (uint8_t *)malloc(carg->slot_stride * TX_QUEUE_SLOTS);
    pthread_mutex_init(&carg->mutex, NULL);
    pthread_cond_init(&carg->cond_not_empty, NULL);
    pthread_cond_init(&carg->cond_not_full, NULL);

    /* Start client command receiver and network TX worker threads */
    pthread_t cmd_th, tx_th;
    pthread_create(&cmd_th, NULL, client_cmd_worker, carg);
    pthread_create(&tx_th, NULL, client_tx_worker, carg);

    struct timespec ts_init;
    clock_gettime(CLOCK_MONOTONIC, &ts_init);
    uint64_t t_last_diag = (uint64_t)ts_init.tv_sec * 1000ULL + (uint64_t)ts_init.tv_nsec / 1000000ULL;
    uint64_t pkts_in = 0;
    uint64_t last_pkts_sent = 0;
    uint64_t last_bytes_sent = 0;
    uint64_t dma_timeouts = 0;
    int consecutive_timeouts = 0;

    /* 1st-order high-pass filter (fc ~ 25 kHz) in 32-bit Q14 fixed-point arithmetic.
     * In a direct-conversion (zero-IF) CMOS receiver like the ESP32-S3, mixer 1/f flicker
     * noise and thermal LO bleed create a ~27 dB baseband mound spanning +/- 20 kHz around 0 Hz.
     * A 1st-order high-pass pole at fc ~ 25 kHz has a +6 dB/octave slope below fc that
     * cancels the -6 dB/octave (1/f^2 power) homodyne flicker mound, restoring a flat
     * passband floor across the center of the waterfall without a wide notch or mound.
     */
    int32_t dc_mean_i = 0;
    int32_t dc_mean_q = 0;
#if !defined(__ARM_NEON) && !defined(__ARM_NEON__)
    int32_t err_i = 0;
    int32_t err_q = 0;
#endif
    bool diag_printed = false;
    uint32_t l1_chunk[1024] __attribute__((aligned(32)));

    while (g_running && carg->client_active) {
        const uint8_t *buf = NULL;
        size_t len = 0;

        int rc = dma_ring_acquire(&ctx->ring, &buf, &len, 100);
        if (!carg->client_active) break;
        if (rc == -ETIMEDOUT || rc == -EAGAIN) {
            dma_timeouts++;
            consecutive_timeouts++;
            if (consecutive_timeouts >= 10) {
                /* Hardware FIFO / DMA stalled for >1000 ms; reset both cleanly to resume streaming */
                wifisdr_ctrl_reset(&ctx->ctrl);
                dma_ring_reset(&ctx->ring);
                consecutive_timeouts = 0;
            }
            continue;
        } else if (rc != 0) {
            break;
        }

        consecutive_timeouts = 0;
        pkts_in++;

        struct timespec ts_now;
        clock_gettime(CLOCK_MONOTONIC, &ts_now);
        uint64_t now_ms = (uint64_t)ts_now.tv_sec * 1000ULL + (uint64_t)ts_now.tv_nsec / 1000000ULL;
        if (now_ms - t_last_diag >= 1000) {
            uint64_t elapsed_ms = now_ms - t_last_diag;
            pthread_mutex_lock(&carg->mutex);
            uint64_t cur_pkts_sent = carg->pkts_sent;
            uint64_t cur_bytes_sent = carg->bytes_sent;
            pthread_mutex_unlock(&carg->mutex);
            uint64_t delta_pkts = cur_pkts_sent - last_pkts_sent;
            uint64_t delta_bytes = cur_bytes_sent - last_bytes_sent;
            last_pkts_sent = cur_pkts_sent;
            last_bytes_sent = cur_bytes_sent;

            wifisdr_diag_info_t diag;
            wifisdr_ctrl_get_diag(&ctx->ctrl, &diag);

            double mb_sec = (double)delta_bytes / (elapsed_ms * 1024.0 * 1024.0 / 1000.0);
            double in_msps = ((double)pkts_in * 16384.0) / (elapsed_ms * 1000.0);
            printf("[rtl_tcp stats] In: %llu pkts (%.2f MSPS), Out: %llu pkts / %llu B (%.2f MB/s), PL[frm=%u seq=%u lost=%u disc=%u drop=%u csum=%u/%u]\n",
                   (unsigned long long)pkts_in, in_msps,
                   (unsigned long long)delta_pkts, (unsigned long long)delta_bytes, mb_sec,
                   diag.frame_count, diag.sequence_id, diag.reorder_lost, diag.reorder_discarded,
                   diag.drop_count, diag.lane0_csum_err, diag.lane1_csum_err);
            pkts_in = 0;
            dma_timeouts = 0;
            t_last_diag = now_ms;
        }

        const uint8_t *payload_ptr = buf;
        size_t payload_bytes = len;
        if (ctx->ring.is_mock) {
            if (len > 8) {
                payload_ptr = buf + 4;
                payload_bytes = len - 8;
            } else {
                payload_bytes = 0;
            }
        }

        if (payload_bytes >= 4) {
            /* Acquire a destination slot in cached userspace memory */
            pthread_mutex_lock(&carg->mutex);
            while (g_running && carg->client_active && carg->count == TX_QUEUE_SLOTS) {
                pthread_cond_wait(&carg->cond_not_full, &carg->mutex);
            }
            if (!g_running || !carg->client_active) {
                pthread_mutex_unlock(&carg->mutex);
                dma_ring_release(&ctx->ring);
                break;
            }
            uint32_t head = carg->head;
            uint8_t *dst_buf = carg->slot_bufs + (size_t)head * carg->slot_stride;
            pthread_mutex_unlock(&carg->mutex);

            /* Rate-adaptive HPF shift to keep cutoff fc ~ 25 kHz across all sample rates */
            uint32_t rate = ctx->current_rate_hz;
            int hpf_shift = 4; /* fc = 24.9 kHz at 2.5 MSPS */
            if (rate >= 25000000) hpf_shift = 8;      /* 30 MSPS+ */
            else if (rate >= 15000000) hpf_shift = 7; /* 20 MSPS */
            else if (rate >= 7500000) hpf_shift = 6;  /* 10 MSPS */
            else if (rate >= 3750000) hpf_shift = 5;  /* 5 MSPS */

            size_t num_pairs = payload_bytes / 4;
            if (num_pairs > (WIFISDR_PACKET_SIZE / 4)) {
                num_pairs = WIFISDR_PACKET_SIZE / 4;
            }
            const uint32_t * __restrict__ p32 = (const uint32_t *)payload_ptr;
            size_t out_bytes = 0;

            if (ctx->raw16) {
                uint32_t * __restrict__ out32 = (uint32_t *)dst_buf;
#if defined(__ARM_NEON) || defined(__ARM_NEON__)
                for (size_t base = 0; base < num_pairs; base += 1024) {
                    size_t chunk = (num_pairs - base > 1024) ? 1024 : (num_pairs - base);
                    fast_axi_burst_copy(l1_chunk, p32 + base, chunk);
                    neon_convert_iq_16bit(out32 + base, l1_chunk, chunk, &dc_mean_i, &dc_mean_q, hpf_shift);
                }
#else
                int32_t m_i = dc_mean_i;
                int32_t m_q = dc_mean_q;
                for (size_t base = 0; base < num_pairs; base += 1024) {
                    size_t chunk = (num_pairs - base > 1024) ? 1024 : (num_pairs - base);
                    fast_axi_burst_copy(l1_chunk, p32 + base, chunk);
                    for (size_t i = 0; i < chunk; i++) {
                        uint32_t w = l1_chunk[i];
                        int32_t xi = (int16_t)(w & 0xFFFFU);
                        int32_t xq = (int16_t)(w >> 16);

                        m_i += ((xi << 14) - m_i) >> hpf_shift;
                        int32_t yi = xi - ((m_i + 8192) >> 14);

                        m_q += ((xq << 14) - m_q) >> hpf_shift;
                        int32_t yq = xq - ((m_q + 8192) >> 14);

                        if (yi < -32768) yi = -32768; else if (yi > 32767) yi = 32767;
                        if (yq < -32768) yq = -32768; else if (yq > 32767) yq = 32767;
                        out32[base + i] = ((uint32_t)(uint16_t)yi) | (((uint32_t)(uint16_t)yq) << 16);
                    }
                }
                dc_mean_i = m_i;
                dc_mean_q = m_q;
#endif
                out_bytes = num_pairs * 4;
            } else {
                uint16_t * __restrict__ out16 = (uint16_t *)dst_buf;
#if defined(__ARM_NEON) || defined(__ARM_NEON__)
                for (size_t base = 0; base < num_pairs; base += 1024) {
                    size_t chunk = (num_pairs - base > 1024) ? 1024 : (num_pairs - base);
                    fast_axi_burst_copy(l1_chunk, p32 + base, chunk);
                    if (!diag_printed && pkts_in >= 6 && base == 0) {
                        const int16_t *s16 = (const int16_t *)l1_chunk;
                        printf("[diag raw s16] s[0..7]: %d, %d, %d, %d, %d, %d, %d, %d\n",
                               s16[0], s16[1], s16[2], s16[3], s16[4], s16[5], s16[6], s16[7]);
                        diag_printed = true;
                    }
                    neon_convert_iq_8bit(out16 + base, l1_chunk, chunk, &dc_mean_i, &dc_mean_q, hpf_shift);
                }
#else
                int32_t m_i = dc_mean_i;
                int32_t m_q = dc_mean_q;
                int32_t e_i = err_i;
                int32_t e_q = err_q;

                for (size_t base = 0; base < num_pairs; base += 1024) {
                    size_t chunk = (num_pairs - base > 1024) ? 1024 : (num_pairs - base);
                    fast_axi_burst_copy(l1_chunk, p32 + base, chunk);
                    if (!diag_printed && pkts_in >= 6 && base == 0) {
                        const int16_t *s16 = (const int16_t *)l1_chunk;
                        printf("[diag raw s16] s[0..7]: %d, %d, %d, %d, %d, %d, %d, %d\n",
                               s16[0], s16[1], s16[2], s16[3], s16[4], s16[5], s16[6], s16[7]);
                        diag_printed = true;
                    }
                    for (size_t i = 0; i < chunk; i++) {
                        uint32_t w = l1_chunk[i];
                        int32_t xi = (int16_t)(w & 0xFFFFU);
                        int32_t xq = (int16_t)(w >> 16);

                        m_i += ((xi << 14) - m_i) >> hpf_shift;
                        int32_t yi = xi - ((m_i + 8192) >> 14);

                        m_q += ((xq << 14) - m_q) >> hpf_shift;
                        int32_t yq = xq - ((m_q + 8192) >> 14);

                        /* First-order noise-shaping error feedback eliminates integer truncation bias */
                        int32_t val_i = yi + e_i;
                        int vi = ((val_i + 2) >> 2) + 128;
                        if (vi < 0) vi = 0; else if (vi > 255) vi = 255;
                        e_i = val_i - ((vi - 128) << 2);

                        int32_t val_q = yq + e_q;
                        int vq = ((val_q + 2) >> 2) + 128;
                        if (vq < 0) vq = 0; else if (vq > 255) vq = 255;
                        e_q = val_q - ((vq - 128) << 2);

                        out16[base + i] = (uint16_t)((uint8_t)vi | ((uint16_t)(uint8_t)vq << 8));
                    }
                }

                dc_mean_i = m_i;
                dc_mean_q = m_q;
                err_i = e_i;
                err_q = e_q;
#endif
                out_bytes = num_pairs * 2;
            }

            /* Release hardware DMA slot immediately before waking network TX thread */
            dma_ring_release(&ctx->ring);

            pthread_mutex_lock(&carg->mutex);
            carg->slot_len[head] = out_bytes;
            carg->head = (head + 1) % TX_QUEUE_SLOTS;
            carg->count++;
            pthread_cond_signal(&carg->cond_not_empty);
            pthread_mutex_unlock(&carg->mutex);
            continue;
        }

        dma_ring_release(&ctx->ring);
    }

    /* Cleanly shut down worker threads without POSIX thread cancellation */
    carg->client_active = false;
    shutdown(client_fd, SHUT_RDWR);
    pthread_mutex_lock(&carg->mutex);
    pthread_cond_broadcast(&carg->cond_not_empty);
    pthread_cond_broadcast(&carg->cond_not_full);
    pthread_mutex_unlock(&carg->mutex);

    pthread_join(tx_th, NULL);
    pthread_join(cmd_th, NULL);

    pthread_mutex_destroy(&carg->mutex);
    pthread_cond_destroy(&carg->cond_not_empty);
    pthread_cond_destroy(&carg->cond_not_full);
    free(carg->slot_bufs);
    free(carg);
    close(client_fd);

    /* Stop streaming and DMA on client disconnect */
    send_esp32_cmd(ctx, "STOP");
    dma_ring_stop(&ctx->ring);
    wifisdr_ctrl_reset(&ctx->ctrl);
    printf("[rtl_tcp] Client disconnected. Radio streaming stopped.\n");
}

static void print_usage(const char *prog) {
    printf("Usage: %s [options]\n", prog);
    printf("WiFiSDR rtl_tcp Network Streaming Server Daemon\n\n");
    printf("Options:\n");
    printf("  -a, --address <ip>  Bind IP address (default: 0.0.0.0)\n");
    printf("  -p, --port <port>   TCP port to listen on (default: 1234)\n");
    printf("  -u, --uart <dev>    ESP32 UART device for tuning commands (e.g. /dev/ttyPS1)\n");
    printf("  -1, --raw16         Stream raw 16-bit signed IQ instead of 8-bit unsigned\n");
    printf("  -h, --help          Show this help message\n");
}

int main(int argc, char *argv[]) {
    setlinebuf(stdout);
    setlinebuf(stderr);
    signal(SIGINT, sig_handler);
    signal(SIGTERM, sig_handler);
    signal(SIGPIPE, SIG_IGN);

    server_ctx_t ctx;
    memset(&ctx, 0, sizeof(ctx));
    pthread_mutex_init(&ctx.uart_mutex, NULL);
    pthread_mutex_init(&ctx.tune_mutex, NULL);
    pthread_cond_init(&ctx.tune_cond, NULL);
    ctx.port = RTL_TCP_DEFAULT_PORT;
    ctx.bind_addr = "0.0.0.0";
    ctx.esp32_uart_fd = -1;
    const char *uart_dev = NULL;

    static struct option long_opts[] = {
        {"address", required_argument, 0, 'a'},
        {"port",    required_argument, 0, 'p'},
        {"uart",    required_argument, 0, 'u'},
        {"raw16",   no_argument,       0, '1'},
        {"help",    no_argument,       0, 'h'},
        {0, 0, 0, 0}
    };

    int opt;
    while ((opt = getopt_long(argc, argv, "a:p:u:1h", long_opts, NULL)) != -1) {
        switch (opt) {
            case 'a': ctx.bind_addr = optarg; break;
            case 'p': ctx.port = atoi(optarg); break;
            case 'u': uart_dev = optarg; break;
            case '1': ctx.raw16 = true; break;
            case 'h':
            default:
                print_usage(argv[0]);
                return (opt == 'h') ? 0 : 1;
        }
    }

    if (!uart_dev) {
        if (access("/dev/ttyPS1", F_OK) == 0) {
            uart_dev = "/dev/ttyPS1";
        }
    }

    if (uart_dev) {
        ctx.esp32_uart_fd = open_esp32_uart(uart_dev);
        if (ctx.esp32_uart_fd >= 0) {
            printf("[rtl_tcp] Connected to ESP32 UART: %s (115200 8N1)\n", uart_dev);
            pthread_t uart_th;
            pthread_create(&uart_th, NULL, esp32_uart_reader, &ctx);
            pthread_detach(uart_th);

            pthread_create(&ctx.tune_th, NULL, esp32_tuner_worker, &ctx);
        } else {
            fprintf(stderr, "Warning: Could not open ESP32 UART device %s\n", uart_dev);
        }
    }

    if (wifisdr_ctrl_init(&ctx.ctrl) != 0) {
        fprintf(stderr, "Error: Failed to init WiFiSDR control.\n");
        return 1;
    }

    if (dma_ring_init(&ctx.ring, 1024, WIFISDR_PACKET_SIZE) != 0) {
        fprintf(stderr, "Error: Failed to init DMA ring buffer.\n");
        wifisdr_ctrl_close(&ctx.ctrl);
        return 1;
    }

    int server_fd = socket(AF_INET, SOCK_STREAM, 0);
    if (server_fd < 0) {
        perror("Failed to create socket");
        return 1;
    }

    int optval = 1;
    setsockopt(server_fd, SOL_SOCKET, SO_REUSEADDR, &optval, sizeof(optval));

    struct sockaddr_in saddr;
    memset(&saddr, 0, sizeof(saddr));
    saddr.sin_family = AF_INET;
    saddr.sin_port = htons(ctx.port);
    inet_pton(AF_INET, ctx.bind_addr, &saddr.sin_addr);

    if (bind(server_fd, (struct sockaddr *)&saddr, sizeof(saddr)) < 0) {
        perror("Failed to bind socket");
        close(server_fd);
        return 1;
    }

    if (listen(server_fd, 2) < 0) {
        perror("Failed to listen");
        close(server_fd);
        return 1;
    }

    printf("\n=======================================================\n");
    printf(" WiFiSDR rtl_tcp Server Daemon Listening on %s:%d\n", ctx.bind_addr, ctx.port);
    printf(" Mode: %s IQ Streaming\n", ctx.raw16 ? "16-Bit Signed" : "8-Bit Unsigned (Standard RTL-SDR)");
    printf(" Ready for SDR++, GQRX, SDR#, WebSDR, GNU Radio\n");
    printf("=======================================================\n\n");

    while (g_running) {
        struct pollfd spfd = {.fd = server_fd, .events = POLLIN};
        int prc = poll(&spfd, 1, 100);
        if (prc <= 0) continue;

        struct sockaddr_in caddr;
        socklen_t clen = sizeof(caddr);
        int client_fd = accept(server_fd, (struct sockaddr *)&caddr, &clen);
        if (client_fd < 0) {
            if (!g_running) break;
            continue;
        }

        char ip_str[INET_ADDRSTRLEN];
        inet_ntop(AF_INET, &caddr.sin_addr, ip_str, sizeof(ip_str));
        printf("[rtl_tcp] Inbound connection from %s:%d\n", ip_str, ntohs(caddr.sin_port));

        serve_client(&ctx, client_fd);
    }

    close(server_fd);
    if (ctx.esp32_uart_fd >= 0) {
        pthread_mutex_lock(&ctx.tune_mutex);
        pthread_cond_signal(&ctx.tune_cond);
        pthread_mutex_unlock(&ctx.tune_mutex);
        pthread_join(ctx.tune_th, NULL);
        close(ctx.esp32_uart_fd);
    }
    dma_ring_stop(&ctx.ring);
    dma_ring_close(&ctx.ring);
    wifisdr_ctrl_close(&ctx.ctrl);

    printf("\n[rtl_tcp] Server stopped cleanly.\n");
    return 0;
}
