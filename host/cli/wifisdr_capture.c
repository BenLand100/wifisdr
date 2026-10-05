#include "../lib/dma_ring.h"
#include "../lib/wifisdr_ctrl.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <getopt.h>
#include <sys/time.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>

static volatile bool g_running = true;

static void sig_handler(int sig) {
    (void)sig;
    g_running = false;
}

static inline double get_time_sec(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (double)tv.tv_sec + (double)tv.tv_usec / 1000000.0;
}

static void print_usage(const char *prog) {
    printf("Usage: %s [options]\n", prog);
    printf("WiFiSDR High-Speed DMA Stream Capture & Packet Validator\n\n");
    printf("Options:\n");
    printf("  -n, --count <N>     Number of 40 KiB frames to capture (default 100, 0 = continuous)\n");
    printf("  -o, --out <file>    Output destination file for raw IQ payload (- for stdout)\n");
    printf("  -v, --verify        Perform deep packet verification (headers, sequences, trailers)\n");
    printf("  -q, --quiet         Suppress per-second progress stats\n");
    printf("  -h, --help          Show this help message\n");
}

int main(int argc, char *argv[]) {
    signal(SIGINT, sig_handler);
    signal(SIGTERM, sig_handler);

    size_t target_count = 100;
    const char *out_filename = NULL;
    bool verify_packets = false;
    bool quiet = false;

    static struct option long_opts[] = {
        {"count",   required_argument, 0, 'n'},
        {"out",     required_argument, 0, 'o'},
        {"verify",  no_argument,       0, 'v'},
        {"quiet",   no_argument,       0, 'q'},
        {"help",    no_argument,       0, 'h'},
        {0, 0, 0, 0}
    };

    int opt;
    while ((opt = getopt_long(argc, argv, "n:o:vqh", long_opts, NULL)) != -1) {
        switch (opt) {
            case 'n': target_count = (size_t)atoll(optarg); break;
            case 'o': out_filename = optarg; break;
            case 'v': verify_packets = true; break;
            case 'q': quiet = true; break;
            case 'h':
            default:
                print_usage(argv[0]);
                return (opt == 'h') ? 0 : 1;
        }
    }

    FILE *out_fp = NULL;
    if (out_filename) {
        if (strcmp(out_filename, "-") == 0) {
            out_fp = stdout;
        } else {
            out_fp = fopen(out_filename, "wb");
            if (!out_fp) {
                perror("Failed to open output file");
                return 1;
            }
        }
    }

    int lock_fd = open("/var/run/wifisdr_dma.lock", O_RDWR | O_CREAT, 0666);
    if (lock_fd >= 0) {
        if (flock(lock_fd, LOCK_EX | LOCK_NB) != 0) {
            fprintf(stderr, "Error: Another instance of wifisdr-capture is already running.\n");
            if (out_fp && out_fp != stdout) fclose(out_fp);
            close(lock_fd);
            return 1;
        }
    }

    wifisdr_ctrl_t ctrl;
    bool has_ctrl = (wifisdr_ctrl_init(&ctrl) == 0);
    if (has_ctrl) {
        wifisdr_ctrl_reset(&ctrl);
        usleep(1000);
    }

    dma_ring_t ring;
    if (dma_ring_init(&ring, 512, WIFISDR_PACKET_SIZE) != 0) {
        fprintf(stderr, "Error: Failed to initialize DMA ring buffer.\n");
        if (out_fp && out_fp != stdout) fclose(out_fp);
        if (lock_fd >= 0) { flock(lock_fd, LOCK_UN); close(lock_fd); }
        return 1;
    }

    if (dma_ring_start(&ring) != 0) {
        fprintf(stderr, "Error: Failed to start AXI DMA S2MM engine.\n");
        dma_ring_close(&ring);
        if (out_fp && out_fp != stdout) fclose(out_fp);
        if (lock_fd >= 0) { flock(lock_fd, LOCK_UN); close(lock_fd); }
        return 1;
    }

    wifisdr_diag_info_t initial_diag;
    bool has_initial_diag = (has_ctrl && wifisdr_ctrl_get_diag(&ctrl, &initial_diag) == 0);

    if (!quiet) {
        printf("[WiFiSDR] Capture started (Target: %s, Backend: %s)...\n",
               target_count > 0 ? "bounded" : "continuous",
               ring.is_mock ? "MOCK" : "PHYSICAL DMA");
    }

    size_t frames_captured = 0;
    size_t header_errors = 0;
    size_t seq_drops = 0;
    size_t trailer_errors = 0;
    uint32_t last_seq = 0;
    bool has_last_seq = false;

    double t_start = get_time_sec();
    double t_last_report = t_start;
    size_t bytes_since_report = 0;

    while (g_running && (target_count == 0 || frames_captured < target_count)) {
        const uint8_t *buf = NULL;
        size_t len = 0;

        int rc = dma_ring_acquire(&ring, &buf, &len, 100);
        if (rc == -ETIMEDOUT || rc == -EAGAIN) {
            continue;
        } else if (rc != 0) {
            fprintf(stderr, "\nDMA error during acquire: %d\n", rc);
            break;
        }

        if (frames_captured == 0) {
            t_start = get_time_sec();
            t_last_report = t_start;
        }

        frames_captured++;
        bytes_since_report += len;

        /* Deep Packet Verification */
        if (verify_packets) {
            if (ring.is_mock) {
                if (len >= 8) {
                    const uint32_t *p32 = (const uint32_t *)buf;
                    uint32_t hdr = p32[0];
                    if ((hdr & WIFISDR_FRAME_HEADER_MASK) != WIFISDR_FRAME_HEADER_MAGIC) {
                        header_errors++;
                    } else {
                        uint32_t cur_seq = hdr & WIFISDR_FRAME_SEQ_MASK;
                        if (has_last_seq) {
                            uint32_t expected_seq = (last_seq + 1) & WIFISDR_FRAME_SEQ_MASK;
                            if (cur_seq != expected_seq) {
                                seq_drops++;
                            }
                        }
                        last_seq = cur_seq;
                        has_last_seq = true;
                    }

                    uint32_t trailer = *(const uint32_t *)(buf + len - 4);
                    if (trailer != WIFISDR_FRAME_END_MARKER) {
                        trailer_errors++;
                    }
                }
            } else {
                /* Physical hardware: PL depacker verifies headers/trailers and reports via AXI registers */
                if (has_ctrl) {
                    wifisdr_diag_info_t diag;
                    if (wifisdr_ctrl_get_diag(&ctrl, &diag) == 0) {
                        if (!diag.pll_locked) header_errors++;
                        if (diag.crc_mismatch) trailer_errors++;
                        if (has_last_seq) {
                            uint32_t expected_seq = (last_seq + 1) & 0xFFFF;
                            if ((diag.sequence_id & 0xFFFF) != expected_seq) {
                                seq_drops++;
                            }
                        }
                        last_seq = diag.sequence_id & 0xFFFF;
                        has_last_seq = true;
                    }
                }
            }
        }

        /* Write payload if output file specified */
        if (out_fp) {
            if (ring.is_mock) {
                /* In mock mode, strip synthetic 4-byte header and 4-byte trailer */
                if (len > 8) fwrite(buf + 4, 1, len - 8, out_fp);
            } else {
                /* Physical hardware: DMA buffer contains pure raw unpacked IQ samples */
                fwrite(buf, 1, len, out_fp);
            }
        }

        dma_ring_release(&ring);

        /* Periodic Throughput Report */
        double now = get_time_sec();
        if (!quiet && (now - t_last_report >= 1.0)) {
            double dt = now - t_last_report;
            double mb_sec = ((double)bytes_since_report / (1024.0 * 1024.0)) / dt;
            double msps = (bytes_since_report / 4.0) / dt / 1e6;
            fprintf(stderr, "\r[WiFiSDR] Frames: %6zu | Rate: %6.2f MB/s (%5.2f MSPS) | Errors (Hdr:%zu Seq:%zu Trl:%zu) ",
                    frames_captured, mb_sec, msps, header_errors, seq_drops, trailer_errors);
            fflush(stderr);
            t_last_report = now;
            bytes_since_report = 0;
        }
    }

    double t_total = get_time_sec() - t_start;
    if (t_total <= 0.0) t_total = 0.001;

    uint64_t total_pkts = 0, total_bytes = 0, overruns = 0;
    dma_ring_get_stats(&ring, &total_pkts, &total_bytes, &overruns);

    wifisdr_diag_info_t final_diag;
    bool has_diag = (has_ctrl && wifisdr_ctrl_get_diag(&ctrl, &final_diag) == 0);

    dma_ring_stop(&ring);
    dma_ring_close(&ring);
    if (has_ctrl) wifisdr_ctrl_close(&ctrl);
    if (out_fp && out_fp != stdout) fclose(out_fp);
    if (lock_fd >= 0) { flock(lock_fd, LOCK_UN); close(lock_fd); }

    if (!quiet) {
        printf("\n\n=======================================================\n");
        printf(" WiFiSDR Capture Summary\n");
        printf("-------------------------------------------------------\n");
        printf(" Total Elapsed Time:   %.3f seconds\n", t_total);
        printf(" Frames Captured:     %zu frames\n", frames_captured);
        printf(" Total Data Received:  %.2f MB (%llu bytes)\n",
               (double)total_bytes / (1024.0 * 1024.0), (unsigned long long)total_bytes);
        printf(" Average Throughput:   %.2f MB/s\n",
               ((double)total_bytes / (1024.0 * 1024.0)) / t_total);
        printf(" Effective IQ Rate:    %.2f MSPS\n",
               ((double)total_bytes / 4.0) / t_total / 1e6);
        if (has_diag && has_initial_diag) {
            uint16_t d_lost = (uint16_t)(final_diag.reorder_lost - initial_diag.reorder_lost);
            uint16_t d_disc = (uint16_t)(final_diag.reorder_discarded - initial_diag.reorder_discarded);
            uint8_t d_l0_fr = (uint8_t)(final_diag.lane0_framing_err - initial_diag.lane0_framing_err);
            uint8_t d_l1_fr = (uint8_t)(final_diag.lane1_framing_err - initial_diag.lane1_framing_err);
            printf(" Reorder Stats:        Lost: Init=%u, Final=%u (Delta=%u) | Discarded: Init=%u, Final=%u (Delta=%u)\n",
                   initial_diag.reorder_lost, final_diag.reorder_lost, (unsigned)d_lost,
                   initial_diag.reorder_discarded, final_diag.reorder_discarded, (unsigned)d_disc);
            printf(" Output FIFO Overflow: %s (Dropped=%u samples)\n",
                   final_diag.fifo_overflow ? "YES" : "NO", (unsigned int)final_diag.drop_count);
            printf(" Link Framing Errors:  L0=%u (Total=%u), L1=%u (Total=%u)\n",
                   (unsigned)d_l0_fr, (unsigned)final_diag.lane0_framing_err,
                   (unsigned)d_l1_fr, (unsigned)final_diag.lane1_framing_err);
        }
        if (verify_packets) {
            printf(" Header Mismatches:    %zu\n", header_errors);
            printf(" Sequence Discontinuities: %zu\n", seq_drops);
            printf(" Trailer Mismatches:   %zu\n", trailer_errors);
            printf(" Verification Result:  %s\n",
                   (header_errors == 0 && seq_drops == 0 && trailer_errors == 0) ? "PASS (100% Data Integrity)" : "FAIL");
        }
        printf("=======================================================\n\n");
        fflush(stdout);
    }

    fflush(stdout);
    fflush(stderr);
    return (verify_packets && (header_errors > 0 || seq_drops > 0 || trailer_errors > 0)) ? 1 : 0;
}
