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
#include <arpa/inet.h>
#include <fcntl.h>
#include <errno.h>

#define RTL_TCP_DEFAULT_PORT 1234
#define RTL_TCP_MAGIC        0x304C5452 /* "RTL0" */
#define RTLSDR_TUNER_R820T   5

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
        write(ctx->esp32_uart_fd, cmd, strlen(cmd));
        write(ctx->esp32_uart_fd, "\n", 1);
        tcdrain(ctx->esp32_uart_fd);
    }
    printf("[ESP32-CMD] %s\n", cmd);
}

static void handle_client_command(server_ctx_t *ctx, uint8_t cmd, uint32_t param) {
    char cmd_buf[64];
    switch (cmd) {
        case 0x01: /* Set Center Frequency */
            ctx->current_freq_hz = param;
            printf("[rtl_tcp] Set frequency: %u Hz (%.3f MHz)\n", param, param / 1e6);
            snprintf(cmd_buf, sizeof(cmd_buf), "FREQ %u", param);
            send_esp32_cmd(ctx, cmd_buf);
            break;
        case 0x02: /* Set Sample Rate */
            ctx->current_rate_hz = param;
            printf("[rtl_tcp] Set sample rate: %u Hz (%.3f MSPS)\n", param, param / 1e6);
            /* Adjust rate divider in PL test generator if in test mode */
            if (param <= 10000000) {
                wifisdr_ctrl_set_mode(&ctx->ctrl, WIFISDR_MODE_LIVE, 3);
            } else {
                wifisdr_ctrl_set_mode(&ctx->ctrl, WIFISDR_MODE_LIVE, 0);
            }
            break;
        case 0x03: /* Set Gain Mode */
            printf("[rtl_tcp] Set gain mode: %u (%s)\n", param, param ? "Manual" : "Auto");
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
            break;
        default:
            printf("[rtl_tcp] Unhandled command: 0x%02X, param: 0x%08X\n", cmd, param);
            break;
    }
}

typedef struct {
    int client_fd;
    server_ctx_t *ctx;
} client_worker_arg_t;

static void *client_cmd_worker(void *arg) {
    client_worker_arg_t *carg = (client_worker_arg_t *)arg;
    int client_fd = carg->client_fd;
    server_ctx_t *ctx = carg->ctx;
    free(carg);

    while (g_running) {
        rtl_tcp_cmd_t pkt;
        ssize_t n = recv(client_fd, &pkt, sizeof(pkt), 0);
        if (n <= 0) break;
        if (n == sizeof(pkt)) {
            uint32_t val = ntohl(pkt.param);
            handle_client_command(ctx, pkt.cmd, val);
        }
    }
    return NULL;
}

static void serve_client(server_ctx_t *ctx, int client_fd) {
    printf("[rtl_tcp] Client connected! Sending handshake...\n");

    /* 1. Send RTL-SDR header */
    rtl_tcp_header_t hdr;
    memcpy(hdr.magic, "RTL0", 4);
    hdr.tuner_type = htonl(RTLSDR_TUNER_R820T);
    hdr.tuner_gain_count = htonl(29);

    if (send(client_fd, &hdr, sizeof(hdr), 0) != sizeof(hdr)) {
        perror("Failed to send RTL header");
        close(client_fd);
        return;
    }

    /* Start client command receiver thread */
    pthread_t cmd_th;
    client_worker_arg_t *carg = (client_worker_arg_t *)malloc(sizeof(client_worker_arg_t));
    carg->client_fd = client_fd;
    carg->ctx = ctx;
    pthread_create(&cmd_th, NULL, client_cmd_worker, carg);

    /* Allocate translation buffer for 8-bit unsigned IQ */
    size_t max_samples = WIFISDR_PACKET_SIZE / 2;
    uint8_t *u8_buf = (uint8_t *)malloc(max_samples);

    printf("[rtl_tcp] Streaming IQ samples to client...\n");
    send_esp32_cmd(ctx, "START");

    while (g_running) {
        const uint8_t *buf = NULL;
        size_t len = 0;

        int rc = dma_ring_acquire(&ctx->ring, &buf, &len, 50);
        if (rc == -ETIMEDOUT || rc == -EAGAIN) {
            continue;
        } else if (rc != 0) {
            break;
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
                /* Stream raw 16-bit IQ */
                ssize_t sent = send(client_fd, payload_ptr, payload_bytes, MSG_NOSIGNAL);
                if (sent < 0 && (errno == EPIPE || errno == ECONNRESET)) {
                    dma_ring_release(&ctx->ring);
                    break;
                }
            } else {
                /* Convert 16-bit signed IQ to 8-bit unsigned IQ */
                const int16_t *s16 = (const int16_t *)payload_ptr;
                size_t num_s = payload_bytes / 2;
                if (num_s > max_samples) num_s = max_samples;
                for (size_t s = 0; s < num_s; s++) {
                    u8_buf[s] = (uint8_t)(((s16[s] >> 2) + 128) & 0xFF);
                }
                ssize_t sent = send(client_fd, u8_buf, num_s, MSG_NOSIGNAL);
                if (sent < 0 && (errno == EPIPE || errno == ECONNRESET)) {
                    dma_ring_release(&ctx->ring);
                    break;
                }
            }
        }

        dma_ring_release(&ctx->ring);
    }

    free(u8_buf);
    pthread_cancel(cmd_th);
    pthread_join(cmd_th, NULL);
    close(client_fd);
    printf("[rtl_tcp] Client disconnected.\n");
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

    if (dma_ring_start(&ctx.ring) != 0) {
        fprintf(stderr, "Error: Failed to start DMA engine.\n");
        dma_ring_close(&ctx.ring);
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
    if (ctx.esp32_uart_fd >= 0) close(ctx.esp32_uart_fd);
    dma_ring_stop(&ctx.ring);
    dma_ring_close(&ctx.ring);
    wifisdr_ctrl_close(&ctx.ctrl);

    printf("\n[rtl_tcp] Server stopped cleanly.\n");
    return 0;
}
