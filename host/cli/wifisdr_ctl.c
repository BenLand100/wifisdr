#include "../lib/wifisdr_ctrl.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <getopt.h>

static void print_usage(const char *prog) {
    printf("Usage: %s [options]\n", prog);
    printf("WiFiSDR Hardware PL Control & Diagnostics Utility\n\n");
    printf("Options:\n");
    printf("  -s, --status        Read and display hardware status & diagnostics\n");
    printf("  -l, --live          Switch to live ESP32-S3 GPIO radio stream\n");
    printf("  -r, --ramp          Select synthetic monotonic ramp test pattern\n");
    printf("  -t, --tone          Select synthetic complex CW sinusoid test pattern\n");
    printf("  -p, --prbs          Select synthetic PRBS noise test pattern\n");
    printf("  -d, --div <N>       Set test pattern rate divider (0-255, default 0)\n");
    printf("  -R, --reset         Issue software reset pulse to PL depacker\n");
    printf("      --esp-reset     Hardware pulse reset to ESP32 (reboots chip)\n");
    printf("      --esp-hold      Assert hardware reset (holds ESP32 button down)\n");
    printf("      --esp-release   Release hardware reset (lets ESP32 run)\n");
    printf("      --esp-bootloader Sequence ESP32 into ROM download bootloader mode (for flashing)\n");
    printf("      --esp-boot-hold Hold ESP32 GPIO 0 LOW (assert boot strapping)\n");
    printf("      --esp-boot-release Release ESP32 GPIO 0 HIGH (normal run strapping)\n");
    printf("      --esp-ping      Send PING to ESP32 over /dev/ttyPS1 and print response\n");
    printf("      --esp-status    Query ESP32 radio/streaming status over /dev/ttyPS1\n");
    printf("      --esp-start     Send START streaming command to ESP32\n");
    printf("      --esp-stop      Send STOP streaming command to ESP32\n");
    printf("      --esp-freq <Hz> Tune ESP32 RF center frequency (e.g. 2412000000)\n");
    printf("      --esp-gain <G>  Set ESP32 baseband/RF gain code (0..63)\n");
    printf("      --esp-cmd <cmd> Send arbitrary command to ESP32 UART\n");
    printf("      --phase-step <N> Step MMCM phase by N steps (+N forward, -N backward, ~14.9 ps/step)\n");
    printf("      --phase-reset   Reset MMCM phase counter tracking to 0\n");
    printf("      --data-late <H> Set data_late bitmask 0xL1L0 (e.g. 0x0000 or 0xFFFF)\n");
    printf("      --pin-errors    Read per-pin marker bit error counts for all 16 pins\n");
    printf("  -h, --help          Show this help message\n");
}

#include <termios.h>
#include <unistd.h>
#include <fcntl.h>

static int send_esp_uart_cmd(const char *cmd, char *resp, size_t resp_len) {
    const char *port = "/dev/ttyPS1";
    int fd = open(port, O_RDWR | O_NOCTTY | O_NDELAY);
    if (fd < 0) {
        perror("Failed to open /dev/ttyPS1");
        return -1;
    }

    struct termios tty;
    if (tcgetattr(fd, &tty) == 0) {
        cfsetospeed(&tty, B115200);
        cfsetispeed(&tty, B115200);
        cfmakeraw(&tty);
        tty.c_cflag |= (CLOCAL | CREAD);
        tty.c_cc[VMIN] = 0;
        tty.c_cc[VTIME] = 3; // 300 ms timeout
        tcsetattr(fd, TCSANOW, &tty);
    }
    tcflush(fd, TCIOFLUSH);

    write(fd, cmd, strlen(cmd));
    if (cmd[strlen(cmd)-1] != '\n') write(fd, "\n", 1);
    tcdrain(fd);

    if (resp && resp_len > 0) {
        size_t total = 0;
        for (int i = 0; i < 20; i++) {
            usleep(25000);
            int n = read(fd, resp + total, resp_len - 1 - total);
            if (n > 0) {
                total += n;
                resp[total] = '\0';
                if (strchr(resp, '\n')) break;
            }
        }
        resp[total] = '\0';
    }
    close(fd);
    return 0;
}

int main(int argc, char *argv[]) {
    wifisdr_ctrl_t ctrl;
    if (wifisdr_ctrl_init(&ctrl) != 0) {
        fprintf(stderr, "Error: Failed to initialize WiFiSDR control interface.\n");
        return 1;
    }

    if (argc < 2) {
        print_usage(argv[0]);
        wifisdr_ctrl_close(&ctrl);
        return 0;
    }

    int opt;
    int mode_to_set = -1;
    uint8_t rate_div = 0;
    bool do_reset = false;
    bool esp_pulse = false;
    bool esp_hold = false;
    bool esp_release = false;
    bool esp_bootloader = false;
    bool esp_boot_hold = false;
    bool esp_boot_release = false;
    bool show_status = false;
    int phase_steps_req = 0;
    bool phase_reset = false;
    int data_late_val = -1;
    bool show_pin_errors = false;
    int decim_to_set = -1;
    const char *esp_cmd_to_send = NULL;
    char esp_cmd_buf[64] = {0};

    static struct option long_opts[] = {
        {"status",      no_argument,       0, 's'},
        {"live",        no_argument,       0, 'l'},
        {"ramp",        no_argument,       0, 'r'},
        {"tone",        no_argument,       0, 't'},
        {"prbs",        no_argument,       0, 'p'},
        {"div",         required_argument, 0, 'd'},
        {"pins",        no_argument,       0, 'P'},
        {"reset",       no_argument,       0, 'R'},
        {"esp-reset",   no_argument,       0, 1001},
        {"esp-hold",    no_argument,       0, 1002},
        {"esp-release", no_argument,       0, 1003},
        {"esp-bootloader", no_argument,    0, 1017},
        {"esp-boot-hold",  no_argument,    0, 1018},
        {"esp-boot-release", no_argument,  0, 1019},
        {"phase-step",  required_argument, 0, 1004},
        {"phase-reset", no_argument,       0, 1005},
        {"data-late",   required_argument, 0, 1006},
        {"pin-errors",  no_argument,       0, 1007},
        {"esp-ping",    no_argument,       0, 1010},
        {"esp-status",  no_argument,       0, 1011},
        {"esp-start",   no_argument,       0, 1012},
        {"esp-stop",    no_argument,       0, 1013},
        {"esp-freq",    required_argument, 0, 1014},
        {"esp-gain",    required_argument, 0, 1015},
        {"esp-cmd",     required_argument, 0, 1016},
        {"decim",       required_argument, 0, 1020},
        {"help",        no_argument,       0, 'h'},
        {0, 0, 0, 0}
    };

    while ((opt = getopt_long(argc, argv, "slrtpd:PRh", long_opts, NULL)) != -1) {
        switch (opt) {
            case 's': show_status = true; break;
            case 'P': {
                uint16_t pins = 0;
                wifisdr_ctrl_get_pins(&ctrl, &pins);
                printf("[WiFiSDR] Physical Pins (0x10): 0x%04X (Lane 1: 0x%02X, Lane 0: 0x%02X)\n",
                       (unsigned)pins, (unsigned)((pins >> 8) & 0xFF), (unsigned)(pins & 0xFF));
                wifisdr_ctrl_close(&ctrl);
                return 0;
            }
            case 'l': mode_to_set = WIFISDR_MODE_LIVE; break;
            case 'r': mode_to_set = WIFISDR_MODE_RAMP; break;
            case 't': mode_to_set = WIFISDR_MODE_CW_TONE; break;
            case 'p': mode_to_set = WIFISDR_MODE_PRBS; break;
            case 'd': rate_div = (uint8_t)atoi(optarg); break;
            case 'R': do_reset = true; break;
            case 1001: esp_pulse = true; break;
            case 1002: esp_hold = true; break;
            case 1003: esp_release = true; break;
            case 1004: phase_steps_req = atoi(optarg); break;
            case 1005: phase_reset = true; break;
            case 1006: data_late_val = (int)strtoul(optarg, NULL, 0); break;
            case 1007: show_pin_errors = true; break;
            case 1010: esp_cmd_to_send = "PING"; break;
            case 1011: esp_cmd_to_send = "STATUS"; break;
            case 1012: esp_cmd_to_send = "START"; break;
            case 1013: esp_cmd_to_send = "STOP"; break;
            case 1014:
                snprintf(esp_cmd_buf, sizeof(esp_cmd_buf), "FREQ %s", optarg);
                esp_cmd_to_send = esp_cmd_buf;
                break;
            case 1015:
                snprintf(esp_cmd_buf, sizeof(esp_cmd_buf), "GAIN %s", optarg);
                esp_cmd_to_send = esp_cmd_buf;
                break;
            case 1016:
                esp_cmd_to_send = optarg;
                break;
            case 1017: esp_bootloader = true; break;
            case 1018: esp_boot_hold = true; break;
            case 1019: esp_boot_release = true; break;
            case 1020: decim_to_set = atoi(optarg); break;
            case 'h':
            default:
                print_usage(argv[0]);
                wifisdr_ctrl_close(&ctrl);
                return (opt == 'h') ? 0 : 1;
        }
    }

    if (decim_to_set >= 0) {
        printf("[WiFiSDR] Setting hardware decimation rate to %d (1=80M, 2=40M, 4=20M, 8=10M...)\n", decim_to_set);
        wifisdr_ctrl_set_decim(&ctrl, (uint8_t)decim_to_set);
    }

    if (do_reset) {
        printf("[WiFiSDR] Resetting PL depacker and FIFOs...\n");
        wifisdr_ctrl_reset(&ctrl);
    }

    if (esp_pulse) {
        printf("[WiFiSDR] Hardware pulse reset on ESP32 EN pin (50 ms)... rebooting chip!\n");
        wifisdr_ctrl_esp_pulse_reset(&ctrl, 50);
    }

    if (esp_hold) {
        printf("[WiFiSDR] Asserting ESP32 hardware reset (holding EN pin LOW)...\n");
        wifisdr_ctrl_esp_reset(&ctrl, true);
    }

    if (esp_release) {
        printf("[WiFiSDR] Releasing ESP32 hardware reset (driving EN pin HIGH)...\n");
        wifisdr_ctrl_esp_reset(&ctrl, false);
    }

    if (esp_bootloader) {
        printf("[WiFiSDR] Sequencing ESP32 into ROM download bootloader mode (GPIO 0 LOW, pulse EN)...\n");
        wifisdr_ctrl_esp_enter_bootloader(&ctrl);
    }

    if (esp_boot_hold) {
        printf("[WiFiSDR] Asserting ESP32 BOOT (holding GPIO 0 LOW)...\n");
        wifisdr_ctrl_esp_boot(&ctrl, true);
    }

    if (esp_boot_release) {
        printf("[WiFiSDR] Releasing ESP32 BOOT (driving GPIO 0 HIGH)...\n");
        wifisdr_ctrl_esp_boot(&ctrl, false);
    }

    if (phase_reset) {
        printf("[WiFiSDR] Resetting MMCM phase step tracking counter to 0...\n");
        wifisdr_ctrl_phase_reset(&ctrl);
    }

    if (phase_steps_req != 0) {
        bool inc = (phase_steps_req > 0);
        int steps = inc ? phase_steps_req : -phase_steps_req;
        printf("[WiFiSDR] Shifting MMCM phase by %d steps (%s, ~%.1f ps, ~%.1f deg)...\n",
               phase_steps_req, inc ? "forward" : "backward",
               (double)steps * 14.88, (double)steps * 14.88 * 360.0 / 4166.7);
        for (int i = 0; i < steps; i++) {
            if (wifisdr_ctrl_phase_step(&ctrl, inc) != 0) {
                fprintf(stderr, "Error: Phase step %d failed or timed out.\n", i);
                break;
            }
        }
    }

    if (data_late_val >= 0) {
        uint8_t l0 = (uint8_t)(data_late_val & 0xFF);
        uint8_t l1 = (uint8_t)((data_late_val >> 8) & 0xFF);
        printf("[WiFiSDR] Setting data_late masks: Lane 1=0x%02X, Lane 0=0x%02X\n", l1, l0);
        wifisdr_ctrl_set_data_late(&ctrl, l0, l1);
    }

    if (mode_to_set >= 0) {
        const char *names[] = {"Live Radio (ESP32)", "Monotonic Ramp", "Complex CW Sinusoid", "PRBS Noise"};
        printf("[WiFiSDR] Configuring PL streaming mode: %s (Rate Divider: %u)...\n",
               names[mode_to_set], (unsigned)rate_div);
        wifisdr_ctrl_set_mode(&ctrl, (wifisdr_test_mode_t)mode_to_set, rate_div);
    }

    if (show_pin_errors) {
        printf("\n=======================================================\n");
        printf(" WiFiSDR Per-Pin Marker Bit Error Counters\n");
        printf("=======================================================\n");
        for (unsigned l = 0; l < 2; l++) {
            printf("--- Lane %u (Core %u) ---\n", l, l);
            for (unsigned p = 0; p < 8; p++) {
                uint32_t cnt = 0;
                wifisdr_ctrl_get_pin_err(&ctrl, l, p, &cnt);
                printf("  Pin %u: %u errors\n", p, (unsigned)cnt);
            }
        }
        printf("=======================================================\n\n");
    }

    if (esp_cmd_to_send) {
        printf("[WiFiSDR] Sending ESP32 UART command: '%s'...\n", esp_cmd_to_send);
        char resp[512] = {0};
        if (send_esp_uart_cmd(esp_cmd_to_send, resp, sizeof(resp)) == 0) {
            printf("[WiFiSDR] ESP32 Response: %s", resp);
            if (resp[0] && resp[strlen(resp)-1] != '\n') printf("\n");
        }
    }

    if (show_status || (mode_to_set < 0 && !do_reset && phase_steps_req == 0 && data_late_val < 0 && !show_pin_errors && !esp_pulse && !esp_hold && !esp_release && !esp_bootloader && !esp_boot_hold && !esp_boot_release && !esp_cmd_to_send)) {
        wifisdr_diag_info_t diag;
        wifisdr_ctrl_get_diag(&ctrl, &diag);

        const char *mode_str = "Unknown";
        switch (diag.current_mode) {
            case WIFISDR_MODE_LIVE:    mode_str = "Live Radio (ESP32-S3 GPIO)"; break;
            case WIFISDR_MODE_RAMP:    mode_str = "Synthetic Monotonic Ramp"; break;
            case WIFISDR_MODE_CW_TONE: mode_str = "Synthetic Complex CW Sinusoid"; break;
            case WIFISDR_MODE_PRBS:    mode_str = "Synthetic PRBS Noise"; break;
        }

        printf("\n=======================================================\n");
        printf(" WiFiSDR PL Status & Diagnostics (Base: 0x%08X)\n", (unsigned)WIFISDR_CTRL_BASE_ADDR);
        printf(" Interface Backend: %s\n", ctrl.is_mock ? "MOCK (Host Emulation)" : "PHYSICAL (/dev/mem)");
        printf("-------------------------------------------------------\n");
        printf(" MMCM PLL Status:     %s\n", diag.pll_locked ? "LOCKED (20 MHz forward clock OK)" : "UNLOCKED (No clock detected)");
        printf(" Stream Activity:     %s\n", diag.frame_active ? "ACTIVE (Data frames streaming)" : "IDLE");
        printf(" CRC Status:          %s\n", diag.crc_mismatch ? "ERROR DETECTED" : "OK (All CRCs match)");
        uint8_t cur_decim = 1;
        wifisdr_ctrl_get_decim(&ctrl, &cur_decim);
        double base_rate = (diag.current_mode == WIFISDR_MODE_LIVE) ? 60.0 : 80.0;
        double eff_rate = base_rate / (cur_decim ? cur_decim : 1);

        printf(" Active Pattern Mode: %s\n", mode_str);
        printf(" Rate Clock Divider:  %u\n", (unsigned)diag.rate_div);
        printf(" Hardware Decimation: %ux (Effective Rate: %.2f MSPS, Base: %.1f MSPS)\n",
               (unsigned)cur_decim, eff_rate, base_rate);
        printf(" Physical Pins (0x10): 0x%04X (Lane 1: 0x%02X, Lane 0: 0x%02X)\n",
               (unsigned)diag.raw_pins, (unsigned)((diag.raw_pins >> 8) & 0xFF), (unsigned)(diag.raw_pins & 0xFF));
        printf(" Frame Counter:       %u frames (%llu bytes)\n",
               (unsigned)diag.frame_count, (unsigned long long)diag.frame_count * WIFISDR_PACKET_SIZE);
        printf(" Sequence ID (Last):  0x%08X\n", (unsigned)diag.sequence_id);
        printf(" Reorder Stats (0x14): Lost=%u, Discarded=%u\n",
               (unsigned)diag.reorder_lost, (unsigned)diag.reorder_discarded);
        printf(" Link Errors  (0x18): L0 Framing=%u, L1 Framing=%u | L0 Csum=%u, L1 Csum=%u\n",
               (unsigned)diag.lane0_framing_err, (unsigned)diag.lane1_framing_err,
               (unsigned)diag.lane0_csum_err, (unsigned)diag.lane1_csum_err);
        printf(" Output FIFO  (0x1C): Overflow=%s, Discarded Samples=%u\n",
               diag.fifo_overflow ? "YES" : "NO", (unsigned)diag.drop_count);
        printf(" MMCM Phase   (0x20): Steps=%d (~%.1f ps, ~%.1f deg), Busy=%s\n",
               (int)diag.phase_steps, (double)diag.phase_steps * 14.88, (double)diag.phase_steps * 14.88 * 360.0 / 4166.7,
               diag.ps_busy ? "YES" : "NO");
        printf(" Data Late    (0x24): L1=0x%02X, L0=0x%02X\n",
               (unsigned)diag.lane1_data_late, (unsigned)diag.lane0_data_late);
        printf(" End Markers  (0x2C): L1 Errors=%u, L0 Errors=%u\n",
               (unsigned)diag.lane1_end_err, (unsigned)diag.lane0_end_err);
        printf("=======================================================\n\n");
    }

    wifisdr_ctrl_close(&ctrl);
    return 0;
}
