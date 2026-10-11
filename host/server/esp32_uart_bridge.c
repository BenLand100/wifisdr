#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stdbool.h>
#include <unistd.h>
#include <signal.h>
#include <getopt.h>
#include <fcntl.h>
#include <errno.h>
#include <termios.h>
#include <poll.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>

#define DEFAULT_PORT 5000
#define DEFAULT_UART "/dev/ttyPS1"
#define DEFAULT_BAUD B115200

static volatile bool g_running = true;

static void sig_handler(int sig) {
    (void)sig;
    g_running = false;
}

static speed_t baud_to_speed(int baud) {
    switch (baud) {
        case 9600: return B9600;
        case 19200: return B19200;
        case 38400: return B38400;
        case 57600: return B57600;
        case 115200: return B115200;
        case 230400: return B230400;
        case 460800: return B460800;
        case 921600: return B921600;
        case 1500000: return B1500000;
        case 2000000: return B2000000;
        default: return B115200;
    }
}

static int open_uart(const char *dev, int baud) {
    int fd = open(dev, O_RDWR | O_NOCTTY | O_NONBLOCK);
    if (fd < 0) {
        perror("open(uart)");
        return -1;
    }

    struct termios tty;
    if (tcgetattr(fd, &tty) != 0) {
        perror("tcgetattr");
        close(fd);
        return -1;
    }

    speed_t spd = baud_to_speed(baud);
    cfsetospeed(&tty, spd);
    cfsetispeed(&tty, spd);
    cfmakeraw(&tty);
    tty.c_cflag |= (CLOCAL | CREAD);
    tty.c_cflag &= ~CRTSCTS; // No hardware flow control
    tty.c_cc[VMIN] = 0;
    tty.c_cc[VTIME] = 0;

    if (tcsetattr(fd, TCSANOW, &tty) != 0) {
        perror("tcsetattr");
        close(fd);
        return -1;
    }
    tcflush(fd, TCIOFLUSH);
    return fd;
}

static void print_usage(const char *prog) {
    printf("WiFiSDR ESP32 UART-to-TCP Bridge\n");
    printf("Usage: %s [options]\n", prog);
    printf("  -p, --port <port>       TCP listen port (default: %d)\n", DEFAULT_PORT);
    printf("  -d, --device <dev>      UART device path (default: %s)\n", DEFAULT_UART);
    printf("  -b, --baud <baud>       Baud rate (default: 115200)\n");
    printf("  -1, --once              Exit after client disconnects\n");
    printf("  -h, --help              Show this help\n");
}

int main(int argc, char **argv) {
    int port = DEFAULT_PORT;
    const char *uart_dev = DEFAULT_UART;
    int baud = 115200;
    bool run_once = false;

    static struct option long_opts[] = {
        {"port",   required_argument, 0, 'p'},
        {"device", required_argument, 0, 'd'},
        {"baud",   required_argument, 0, 'b'},
        {"once",   no_argument,       0, '1'},
        {"help",   no_argument,       0, 'h'},
        {0, 0, 0, 0}
    };

    int opt;
    while ((opt = getopt_long(argc, argv, "p:d:b:1h", long_opts, NULL)) != -1) {
        switch (opt) {
            case 'p': port = atoi(optarg); break;
            case 'd': uart_dev = optarg; break;
            case 'b': baud = atoi(optarg); break;
            case '1': run_once = true; break;
            case 'h':
            default:
                print_usage(argv[0]);
                return (opt == 'h') ? 0 : 1;
        }
    }

    signal(SIGINT, sig_handler);
    signal(SIGTERM, sig_handler);
    signal(SIGPIPE, SIG_IGN);

    int uart_fd = open_uart(uart_dev, baud);
    if (uart_fd < 0) {
        fprintf(stderr, "Failed to open UART device %s\n", uart_dev);
        return 1;
    }

    int listen_fd = socket(AF_INET, SOCK_STREAM, 0);
    if (listen_fd < 0) {
        perror("socket");
        close(uart_fd);
        return 1;
    }

    int reuse = 1;
    setsockopt(listen_fd, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));

    struct sockaddr_in serv_addr;
    memset(&serv_addr, 0, sizeof(serv_addr));
    serv_addr.sin_family = AF_INET;
    serv_addr.sin_addr.s_addr = htonl(INADDR_ANY);
    serv_addr.sin_port = htons(port);

    if (bind(listen_fd, (struct sockaddr *)&serv_addr, sizeof(serv_addr)) < 0) {
        perror("bind");
        close(listen_fd);
        close(uart_fd);
        return 1;
    }

    if (listen(listen_fd, 1) < 0) {
        perror("listen");
        close(listen_fd);
        close(uart_fd);
        return 1;
    }

    printf("[WiFiSDR-Bridge] Listening on 0.0.0.0:%d -> %s (%d baud)\n", port, uart_dev, baud);

    while (g_running) {
        struct sockaddr_in cli_addr;
        socklen_t cli_len = sizeof(cli_addr);

        // Accept with timeout or poll
        struct pollfd pfd_listen = { .fd = listen_fd, .events = POLLIN };
        int pr = poll(&pfd_listen, 1, 500);
        if (pr <= 0) continue;

        int client_fd = accept(listen_fd, (struct sockaddr *)&cli_addr, &cli_len);
        if (client_fd < 0) {
            if (errno == EINTR) break;
            continue;
        }

        int nodelay = 1;
        setsockopt(client_fd, IPPROTO_TCP, TCP_NODELAY, &nodelay, sizeof(nodelay));

        char client_ip[INET_ADDRSTRLEN];
        inet_ntop(AF_INET, &cli_addr.sin_addr, client_ip, sizeof(client_ip));
        printf("[WiFiSDR-Bridge] Client connected from %s:%d\n", client_ip, ntohs(cli_addr.sin_port));

        tcflush(uart_fd, TCIOFLUSH);

        uint8_t buf[4096];
        while (g_running) {
            struct pollfd fds[2];
            fds[0].fd = client_fd;
            fds[0].events = POLLIN;
            fds[1].fd = uart_fd;
            fds[1].events = POLLIN;

            int ret = poll(fds, 2, 500);
            if (ret < 0) {
                if (errno == EINTR) break;
                break;
            }
            if (ret == 0) continue;

            // Network -> UART
            if (fds[0].revents & POLLIN) {
                ssize_t n = read(client_fd, buf, sizeof(buf));
                if (n <= 0) {
                    printf("[WiFiSDR-Bridge] Client disconnected.\n");
                    break;
                }
                ssize_t written = 0;
                while (written < n) {
                    ssize_t w = write(uart_fd, buf + written, n - written);
                    if (w < 0) {
                        if (errno == EAGAIN || errno == EWOULDBLOCK) {
                            usleep(100);
                            continue;
                        }
                        break;
                    }
                    written += w;
                }
            }

            // UART -> Network
            if (fds[1].revents & POLLIN) {
                ssize_t n = read(uart_fd, buf, sizeof(buf));
                if (n > 0) {
                    ssize_t written = 0;
                    while (written < n) {
                        ssize_t w = write(client_fd, buf + written, n - written);
                        if (w < 0) {
                            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                                usleep(100);
                                continue;
                            }
                            break;
                        }
                        written += w;
                    }
                }
            }

            if (fds[0].revents & (POLLHUP | POLLERR)) {
                printf("[WiFiSDR-Bridge] Socket error/hup.\n");
                break;
            }
        }

        close(client_fd);
        if (run_once) break;
    }

    close(listen_fd);
    close(uart_fd);
    printf("[WiFiSDR-Bridge] Shutting down.\n");
    return 0;
}
