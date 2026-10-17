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
        write(ctx->esp32_uart_fd, cmd, strlen(cmd));
        write(ctx->esp32_uart_fd, "\n", 1);
        tcdrain(ctx->esp32_uart_fd);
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
        case 0x03: /* Set Gain Mode */
            printf("[rtl_tcp] Set gain mode: %u (%s)\n", param, param ? "Manual" : "Auto");
            if (param == 0) {
                send_esp32_cmd(ctx, "GAIN 48");
            }
            break;
        case 0x04: /* Set Tuner Gain (tenth-dB) */
            ctx->current_gain_tenth_db = (int)param;
            printf("[rtl_tcp] Set tuner gain: %.1f dB\n", param / 10.0);
            int gain_idx = (int)param;
            if (gain_idx > 63) {
                /* Map 0..496 tenth-dB (R820T gain scale) to 0..63 ESP32 gain index */
                gain_idx = (gain_idx * 63 + 248) / 496;
                if (gain_idx > 63) gain_idx = 63;
            }
            snprintf(cmd_buf, sizeof(cmd_buf), "GAIN %d", gain_idx);
            send_esp32_cmd(ctx, cmd_buf);
            break;
        case 0x08: /* Set AGC Mode */
            printf("[rtl_tcp] Set AGC mode: %u\n", param);
            if (param != 0) {
                send_esp32_cmd(ctx, "GAIN 48");
            }
            break;
        default:
            printf("[rtl_tcp] Unhandled command: 0x%02X, param: 0x%08X\n", cmd, param);
            break;
    }
}

typedef struct {
    int client_fd;
    server_ctx_t *ctx;
    volatile bool client_active;
} client_worker_arg_t;

static void *client_cmd_worker(void *arg) {
    client_worker_arg_t *carg = (client_worker_arg_t *)arg;
    int client_fd = carg->client_fd;
    server_ctx_t *ctx = carg->ctx;

    while (g_running && carg->client_active) {
        rtl_tcp_cmd_t pkt;
        ssize_t n = recv(client_fd, &pkt, sizeof(pkt), 0);
        if (n <= 0) break;
        if (n == sizeof(pkt)) {
            uint32_t val = ntohl(pkt.param);
            handle_client_command(ctx, pkt.cmd, val);
        }
    }
    carg->client_active = false;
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
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            struct pollfd pfd = {.fd = fd, .events = POLLOUT};
            int prc = poll(&pfd, 1, 50);
            if (prc > 0 && (pfd.revents & POLLOUT)) continue;
            if (prc == 0) {
                timeout_count++;
                if (timeout_count < 20) continue; /* Allow up to 1000ms TCP backpressure */
            }
        }
        return false;
    }
    return (total == len);
}

static void serve_client(server_ctx_t *ctx, int client_fd) {
    printf("[rtl_tcp] Client connected! Configuring socket and handshake...\n");

    /* 1. Configure socket options for high-throughput, low-latency streaming */
    int nodelay = 1;
    setsockopt(client_fd, IPPROTO_TCP, TCP_NODELAY, &nodelay, sizeof(nodelay));
    int sndbuf = 2 * 1024 * 1024; // 2 MB TCP send buffer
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

    /* Start client command receiver thread */
    pthread_t cmd_th;
    client_worker_arg_t *carg = (client_worker_arg_t *)malloc(sizeof(client_worker_arg_t));
    carg->client_fd = client_fd;
    carg->ctx = ctx;
    carg->client_active = true;
    pthread_create(&cmd_th, NULL, client_cmd_worker, carg);

    /* Allocate translation buffer for 8-bit unsigned IQ */
    size_t max_samples = WIFISDR_PACKET_SIZE;
    uint8_t *u8_buf = (uint8_t *)malloc(max_samples);

    struct timespec ts_init;
    clock_gettime(CLOCK_MONOTONIC, &ts_init);
    uint64_t t_last_diag = (uint64_t)ts_init.tv_sec * 1000ULL + (uint64_t)ts_init.tv_nsec / 1000000ULL;
    uint64_t pkts_in = 0;
    uint64_t pkts_sent = 0;
    uint64_t bytes_sent = 0;
    uint64_t dma_timeouts = 0;
    int consecutive_timeouts = 0;

    /* Ultra-narrow single-channel DC tracking running average (fc ~ 48 Hz at 2.5 MSPS).
     * Hardware PL sub-ADC engine already eliminates all 16-phase interleaving mismatches
     * and carrier LO offset prior to decimation; this single-channel tracking eliminates
     * any residual fractional millivolt offset without notching the baseband spectrum.
     */
    int64_t dc_mean_i = 0;
    int64_t dc_mean_q = 0;
    int32_t err_i = 0;
    int32_t err_q = 0;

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
            double mb_sec = (double)bytes_sent / (elapsed_ms * 1024.0 * 1024.0 / 1000.0);
            double in_msps = ((double)pkts_in * 16384.0) / (elapsed_ms * 1000.0);
            printf("[rtl_tcp stats] In: %llu pkts (%.2f MSPS), Out: %llu pkts (%.2f MB/s), Timeouts: %llu, Overruns: %llu\n",
                   (unsigned long long)pkts_in, in_msps, (unsigned long long)pkts_sent, mb_sec,
                   (unsigned long long)dma_timeouts, (unsigned long long)ctx->ring.overruns);
            pkts_in = 0;
            pkts_sent = 0;
            bytes_sent = 0;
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

        if (payload_bytes > 0) {
            if (ctx->raw16) {
                /* Stream raw 16-bit IQ with residual DC offset tracking */
                int16_t *s16 = (int16_t *)payload_ptr;
                size_t num_s = payload_bytes / 2;
                num_s &= ~1UL;
                for (size_t s = 0; s < num_s; s += 2) {
                    int32_t xi = s16[s];
                    int32_t xq = s16[s + 1];

                    dc_mean_i += ((int64_t)(xi << 16) - dc_mean_i) >> 13;
                    int32_t yi = xi - (int32_t)((dc_mean_i + 32768) >> 16);

                    dc_mean_q += ((int64_t)(xq << 16) - dc_mean_q) >> 13;
                    int32_t yq = xq - (int32_t)((dc_mean_q + 32768) >> 16);

                    if (yi < -32768) yi = -32768; else if (yi > 32767) yi = 32767;
                    if (yq < -32768) yq = -32768; else if (yq > 32767) yq = 32767;
                    s16[s] = (int16_t)yi;
                    s16[s + 1] = (int16_t)yq;
                }
                if (!send_all(client_fd, payload_ptr, payload_bytes, &carg->client_active)) {
                    dma_ring_release(&ctx->ring);
                    break;
                }
                pkts_sent++;
                bytes_sent += payload_bytes;
            } else {
                /* Hardware PL already decimates and calibrates sub-ADC offsets; apply ultra-narrow
                 * EMA tracking (fc ~ 48 Hz at 2.5 MSPS, Shift 13) to eliminate any residual millivolt
                 * carrier offset, then convert 16-bit signed IQ to 8-bit unsigned RTL-SDR format */
                const int16_t *s16 = (const int16_t *)payload_ptr;
                size_t num_s = payload_bytes / 2;
                if (num_s > max_samples) num_s = max_samples;
                num_s &= ~1UL; /* Ensure pairs of I and Q */

                if (pkts_sent == 5) {
                    printf("[diag raw s16] s[0..7]: %d, %d, %d, %d, %d, %d, %d, %d\n",
                           s16[0], s16[1], s16[2], s16[3], s16[4], s16[5], s16[6], s16[7]);
                }
                for (size_t s = 0; s < num_s; s += 2) {
                    int32_t xi = s16[s];
                    int32_t xq = s16[s + 1];

                    dc_mean_i += ((int64_t)(xi << 16) - dc_mean_i) >> 12;
                    int32_t yi = xi - (int32_t)((dc_mean_i + 32768) >> 16);

                    dc_mean_q += ((int64_t)(xq << 16) - dc_mean_q) >> 12;
                    int32_t yq = xq - (int32_t)((dc_mean_q + 32768) >> 16);

                    /* First-order noise-shaping error feedback eliminates integer truncation bias */
                    int32_t val_i = yi + err_i;
                    int vi = ((val_i + 2) >> 2) + 128;
                    if (vi < 0) vi = 0; else if (vi > 255) vi = 255;
                    err_i = val_i - ((vi - 128) << 2);
                    u8_buf[s] = (uint8_t)vi;

                    int32_t val_q = yq + err_q;
                    int vq = ((val_q + 2) >> 2) + 128;
                    if (vq < 0) vq = 0; else if (vq > 255) vq = 255;
                    err_q = val_q - ((vq - 128) << 2);
                    u8_buf[s + 1] = (uint8_t)vq;
                }

                if (!send_all(client_fd, u8_buf, num_s, &carg->client_active)) {
                    dma_ring_release(&ctx->ring);
                    break;
                }
                pkts_sent++;
                bytes_sent += num_s;
            }
        }

        dma_ring_release(&ctx->ring);
    }

    carg->client_active = false;
    pthread_cancel(cmd_th);
    pthread_join(cmd_th, NULL);
    free(carg);
    free(u8_buf);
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

    if (dma_ring_init(&ctx.ring, 512, WIFISDR_PACKET_SIZE) != 0) {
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
