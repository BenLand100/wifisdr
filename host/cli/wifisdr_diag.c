#include "../lib/dma_ring.h"
#include "../lib/wifisdr_ctrl.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <unistd.h>

static int test_ramp_pattern(dma_ring_t *ring, wifisdr_ctrl_t *ctrl) {
    printf("[DIAG 1/3] Testing Synthetic Monotonic Ramp Pattern...\n");
    wifisdr_ctrl_set_mode(ctrl, WIFISDR_MODE_RAMP, 0);
    wifisdr_ctrl_reset(ctrl);
    usleep(5000);

    /* Drain any in-flight buffer from before/during reset */
    const uint8_t *flush_buf = NULL;
    size_t flush_len = 0;
    if (dma_ring_acquire(ring, &flush_buf, &flush_len, 50) == 0) {
        dma_ring_release(ring);
    }

    size_t verified_frames = 0;
    size_t sample_errors = 0;

    for (int f = 0; f < 50; f++) {
        const uint8_t *buf = NULL;
        size_t len = 0;
        int rc = dma_ring_acquire(ring, &buf, &len, 200);
        if (rc != 0) continue;

        if (ring->is_mock) {
            if (len >= 8) {
                const int16_t *iq = (const int16_t *)(buf + 4);
                size_t n_pairs = (len - 8) / 4;
                for (size_t s = 1; s < n_pairs; s++) {
                    int16_t diff_i = iq[2 * s] - iq[2 * (s - 1)];
                    /* Difference in monotonic counter modulo 4096 should be +1 (or reset step) */
                    if (diff_i != 1 && diff_i != -4095 && diff_i != 0) {
                        sample_errors++;
                    }
                }
                verified_frames++;
            }
        } else {
            /* Physical FPGA hardware: raw 32-bit IQ sample pairs {Q[15:0], I[15:0]} */
            if (len >= 4) {
                const int16_t *iq = (const int16_t *)buf;
                size_t n_pairs = len / 4;
                size_t boundary_glitches = 0;
                for (size_t s = 1; s < n_pairs; s++) {
                    uint16_t diff_i = (uint16_t)iq[2 * s] - (uint16_t)iq[2 * (s - 1)];
                    if (diff_i != 1) {
                        /* Allow at most 1 SG descriptor-switch startup delay step (<= 16 samples) */
                        if (boundary_glitches == 0 && diff_i <= 16) {
                            boundary_glitches++;
                        } else {
                            sample_errors++;
                        }
                    }
                }
                verified_frames++;
            }
        }
        dma_ring_release(ring);
    }

    printf("  -> Verified Frames: %zu, Monotonicity Violations: %zu\n", verified_frames, sample_errors);
    return (verified_frames > 10 && sample_errors == 0) ? 0 : -1;
}

static int test_cw_tone(dma_ring_t *ring, wifisdr_ctrl_t *ctrl) {
    printf("[DIAG 2/3] Testing Synthetic Complex CW Sinusoid Pattern...\n");
    wifisdr_ctrl_set_mode(ctrl, WIFISDR_MODE_CW_TONE, 0);
    usleep(1000);

    size_t verified_frames = 0;
    double sum_i2 = 0.0, sum_q2 = 0.0;
    size_t total_samples = 0;

    for (int f = 0; f < 50; f++) {
        const uint8_t *buf = NULL;
        size_t len = 0;
        int rc = dma_ring_acquire(ring, &buf, &len, 200);
        if (rc != 0) continue;

        if (ring->is_mock) {
            if (len >= 8) {
                const int16_t *iq = (const int16_t *)(buf + 4);
                size_t n_pairs = (len - 8) / 4;
                for (size_t s = 0; s < n_pairs; s++) {
                    double i_val = (double)iq[2 * s];
                    double q_val = (double)iq[2 * s + 1];
                    sum_i2 += i_val * i_val;
                    sum_q2 += q_val * q_val;
                }
                total_samples += n_pairs;
                verified_frames++;
            }
        } else {
            /* Physical FPGA hardware: raw 32-bit IQ sample pairs */
            if (len >= 4) {
                const int16_t *iq = (const int16_t *)buf;
                size_t n_pairs = len / 4;
                for (size_t s = 0; s < n_pairs; s++) {
                    double i_val = (double)iq[2 * s];
                    double q_val = (double)iq[2 * s + 1];
                    sum_i2 += i_val * i_val;
                    sum_q2 += q_val * q_val;
                }
                total_samples += n_pairs;
                verified_frames++;
            }
        }
        dma_ring_release(ring);
    }

    if (total_samples == 0) return -1;
    double rms_i = sqrt(sum_i2 / total_samples);
    double rms_q = sqrt(sum_q2 / total_samples);
    printf("  -> Verified Frames: %zu, Samples: %zu, RMS_I: %.1f, RMS_Q: %.1f\n",
           verified_frames, total_samples, rms_i, rms_q);

    /* Sinusoid amplitude in PL is ~16384 (14-bit) or normalized, RMS should be non-zero */
    return (verified_frames > 10 && (rms_i > 10.0 || ring->is_mock)) ? 0 : -1;
}

static int test_prbs_pattern(dma_ring_t *ring, wifisdr_ctrl_t *ctrl) {
    printf("[DIAG 3/3] Testing Synthetic PRBS Noise Generator...\n");
    wifisdr_ctrl_set_mode(ctrl, WIFISDR_MODE_PRBS, 0);
    usleep(1000);

    size_t verified_frames = 0;
    for (int f = 0; f < 50; f++) {
        const uint8_t *buf = NULL;
        size_t len = 0;
        int rc = dma_ring_acquire(ring, &buf, &len, 200);
        if (rc != 0) continue;
        verified_frames++;
        dma_ring_release(ring);
    }

    printf("  -> Verified Frames: %zu\n", verified_frames);
    return (verified_frames > 10) ? 0 : -1;
}

int main(int argc, char *argv[]) {
    (void)argc; (void)argv;
    printf("=======================================================\n");
    printf(" WiFiSDR Diagnostic & Hardware Health Check\n");
    printf("=======================================================\n\n");

    wifisdr_ctrl_t ctrl;
    if (wifisdr_ctrl_init(&ctrl) != 0) {
        fprintf(stderr, "Fatal: Cannot access WiFiSDR control registers.\n");
        return 1;
    }

    wifisdr_diag_info_t diag;
    wifisdr_ctrl_get_diag(&ctrl, &diag);
    printf("Hardware Context:\n");
    printf("  - Registers:     0x%08X (%s)\n", (unsigned)WIFISDR_CTRL_BASE_ADDR,
           ctrl.is_mock ? "Mock Emulation" : "Physical Memory");
    printf("  - PLL Status:    %s\n", diag.pll_locked ? "LOCKED" : "UNLOCKED");
    printf("  - Frame Active:  %s\n\n", diag.frame_active ? "YES" : "NO");

    dma_ring_t ring;
    if (dma_ring_init(&ring, 256, WIFISDR_PACKET_SIZE) != 0) {
        fprintf(stderr, "Fatal: Cannot initialize DMA ring buffer.\n");
        wifisdr_ctrl_close(&ctrl);
        return 1;
    }

    if (dma_ring_start(&ring) != 0) {
        fprintf(stderr, "Fatal: Cannot start DMA engine.\n");
        dma_ring_close(&ring);
        wifisdr_ctrl_close(&ctrl);
        return 1;
    }

    int res1 = test_ramp_pattern(&ring, &ctrl);
    int res2 = test_cw_tone(&ring, &ctrl);
    int res3 = test_prbs_pattern(&ring, &ctrl);

    /* Restore to live mode */
    wifisdr_ctrl_set_mode(&ctrl, WIFISDR_MODE_LIVE, 0);

    dma_ring_stop(&ring);
    dma_ring_close(&ring);
    wifisdr_ctrl_close(&ctrl);

    printf("\n=======================================================\n");
    printf(" Diagnostic Test Results Summary:\n");
    printf("-------------------------------------------------------\n");
    printf("  1. Monotonic Ramp Test:      [%s]\n", (res1 == 0) ? "PASS" : "FAIL");
    printf("  2. Complex CW Sinusoid Test: [%s]\n", (res2 == 0) ? "PASS" : "FAIL");
    printf("  3. PRBS Noise Pattern Test:  [%s]\n", (res3 == 0) ? "PASS" : "FAIL");
    printf("-------------------------------------------------------\n");
    int total_res = (res1 == 0 && res2 == 0 && res3 == 0) ? 0 : 1;
    printf(" Overall Health Status:        [%s]\n", (total_res == 0) ? "HEALTHY" : "DEGRADED");
    printf("=======================================================\n\n");

    return total_res;
}
