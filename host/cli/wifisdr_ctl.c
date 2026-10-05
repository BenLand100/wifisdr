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
    printf("      --phase-step <N> Step MMCM phase by N steps (+N forward, -N backward, ~14.9 ps/step)\n");
    printf("      --phase-reset   Reset MMCM phase counter tracking to 0\n");
    printf("      --data-late <H> Set data_late bitmask 0xL1L0 (e.g. 0x0000 or 0xFFFF)\n");
    printf("      --pin-errors    Read per-pin marker bit error counts for all 16 pins\n");
    printf("  -h, --help          Show this help message\n");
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
    bool show_status = false;
    int phase_steps_req = 0;
    bool phase_reset = false;
    int data_late_val = -1;
    bool show_pin_errors = false;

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
        {"phase-step",  required_argument, 0, 1004},
        {"phase-reset", no_argument,       0, 1005},
        {"data-late",   required_argument, 0, 1006},
        {"pin-errors",  no_argument,       0, 1007},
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
            case 'h':
            default:
                print_usage(argv[0]);
                wifisdr_ctrl_close(&ctrl);
                return (opt == 'h') ? 0 : 1;
        }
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

    if (show_status || (mode_to_set < 0 && !do_reset && phase_steps_req == 0 && data_late_val < 0 && !show_pin_errors)) {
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
        printf(" Active Pattern Mode: %s\n", mode_str);
        printf(" Rate Clock Divider:  %u\n", (unsigned)diag.rate_div);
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
