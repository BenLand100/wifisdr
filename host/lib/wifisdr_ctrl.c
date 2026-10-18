#include "wifisdr_ctrl.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <errno.h>

int wifisdr_ctrl_init(wifisdr_ctrl_t *ctx) {
    if (!ctx) return -1;
    memset(ctx, 0, sizeof(*ctx));
    ctx->fd = -1;

    /* First attempt: open /dev/mem to access physical 0x43C00000 */
    ctx->fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (ctx->fd >= 0) {
        void *map = mmap(NULL, WIFISDR_CTRL_REG_SIZE, PROT_READ | PROT_WRITE,
                         MAP_SHARED, ctx->fd, (off_t)WIFISDR_CTRL_BASE_ADDR);
        if (map != MAP_FAILED) {
            ctx->regs = (volatile uint32_t *)map;
            ctx->is_mock = false;
            return 0;
        }
        close(ctx->fd);
        ctx->fd = -1;
    }

    /* Fallback: Software Mock Mode for development & CI verification */
    ctx->is_mock = true;
    ctx->mock_cr = WIFISDR_CR_ESP_RST_N;
    ctx->mock_sr = WIFISDR_SR_PLL_LOCKED | WIFISDR_SR_FRAME_ACTIVE;
    ctx->mock_frame_cnt = 42;
    ctx->mock_seq_id = 0x002A;
    return 0;
}

void wifisdr_ctrl_close(wifisdr_ctrl_t *ctx) {
    if (!ctx) return;
    if (!ctx->is_mock && ctx->regs) {
        munmap((void *)ctx->regs, WIFISDR_CTRL_REG_SIZE);
        ctx->regs = NULL;
    }
    if (ctx->fd >= 0) {
        close(ctx->fd);
        ctx->fd = -1;
    }
}

int wifisdr_ctrl_reset(wifisdr_ctrl_t *ctx) {
    if (!ctx) return -1;
    if (ctx->is_mock) {
        ctx->mock_frame_cnt = 0;
        ctx->mock_seq_id = 0;
        return 0;
    }

    uint32_t cr = ctx->regs[WIFISDR_REG_CR / 4];
    ctx->regs[WIFISDR_REG_CR / 4] = cr | WIFISDR_CR_SOFT_RESET;
    usleep(100);
    ctx->regs[WIFISDR_REG_CR / 4] = cr & ~WIFISDR_CR_SOFT_RESET;
    return 0;
}

int wifisdr_ctrl_set_mode(wifisdr_ctrl_t *ctx, wifisdr_test_mode_t mode, uint8_t rate_div) {
    if (!ctx) return -1;
    uint32_t cr_val = 0;

    if (mode == WIFISDR_MODE_LIVE) {
        cr_val = 0; /* Live ESP32 mode */
    } else {
        uint32_t sel = 0;
        switch (mode) {
            case WIFISDR_MODE_RAMP:    sel = 0; break;
            case WIFISDR_MODE_CW_TONE: sel = 1; break;
            case WIFISDR_MODE_PRBS:    sel = 2; break;
            default: return -1;
        }
        cr_val = WIFISDR_CR_TEST_MODE_EN |
                 (sel << WIFISDR_CR_TEST_MODE_SHIFT) |
                 (((uint32_t)rate_div) << WIFISDR_CR_RATE_DIV_SHIFT);
    }

    if (ctx->is_mock) {
        ctx->mock_cr = (ctx->mock_cr & (WIFISDR_CR_ESP_RST_N | WIFISDR_CR_ESP_BOOT_N | WIFISDR_CR_DECIM_MASK)) | cr_val;
        return 0;
    }

    uint32_t cur_cr = ctx->regs[WIFISDR_REG_CR / 4];
    ctx->regs[WIFISDR_REG_CR / 4] = (cur_cr & (WIFISDR_CR_ESP_RST_N | WIFISDR_CR_ESP_BOOT_N | WIFISDR_CR_DECIM_MASK)) | cr_val;
    return 0;
}

int wifisdr_ctrl_set_decim(wifisdr_ctrl_t *ctx, uint8_t decim) {
    if (!ctx) return -1;
    if (decim == 0) decim = 1;
    uint32_t val = (((uint32_t)decim << WIFISDR_CR_DECIM_SHIFT) & WIFISDR_CR_DECIM_MASK);
    if (ctx->is_mock) {
        ctx->mock_cr = (ctx->mock_cr & ~WIFISDR_CR_DECIM_MASK) | val;
        return 0;
    }
    uint32_t cur_cr = ctx->regs[WIFISDR_REG_CR / 4];
    ctx->regs[WIFISDR_REG_CR / 4] = (cur_cr & ~WIFISDR_CR_DECIM_MASK) | val;
    return 0;
}

int wifisdr_ctrl_get_decim(wifisdr_ctrl_t *ctx, uint8_t *decim) {
    if (!ctx || !decim) return -1;
    uint32_t cr = ctx->is_mock ? ctx->mock_cr : ctx->regs[WIFISDR_REG_CR / 4];
    *decim = (uint8_t)((cr & WIFISDR_CR_DECIM_MASK) >> WIFISDR_CR_DECIM_SHIFT);
    if (*decim == 0) *decim = 1;
    return 0;
}

int wifisdr_ctrl_get_diag(wifisdr_ctrl_t *ctx, wifisdr_diag_info_t *info) {
    if (!ctx || !info) return -1;
    memset(info, 0, sizeof(*info));

    uint32_t cr = 0, sr = 0, fcnt = 0, seq = 0, pins = 0;
    uint32_t reorder_diag = 0, link_errs = 0, fifo_diag = 0;
    uint32_t phase_ctrl = 0, data_late = 0, end_errs = 0;
    if (ctx->is_mock) {
        cr = ctx->mock_cr;
        sr = ctx->mock_sr;
        fcnt = ctx->mock_frame_cnt++;
        seq = ctx->mock_seq_id++;
        pins = 0;
    } else {
        cr = ctx->regs[WIFISDR_REG_CR / 4];
        sr = ctx->regs[WIFISDR_REG_SR / 4];
        fcnt = ctx->regs[WIFISDR_REG_FRAME_CNT / 4];
        seq = ctx->regs[WIFISDR_REG_SEQ_ID / 4];
        pins = ctx->regs[WIFISDR_REG_RAW_PINS / 4];
        reorder_diag = ctx->regs[WIFISDR_REG_REORDER_DIAG / 4];
        link_errs = ctx->regs[WIFISDR_REG_LINK_ERRS / 4];
        fifo_diag = ctx->regs[WIFISDR_REG_FIFO_DIAG / 4];
        phase_ctrl = ctx->regs[WIFISDR_REG_PHASE_CTRL / 4];
        data_late  = ctx->regs[WIFISDR_REG_DATA_LATE / 4];
        end_errs   = ctx->regs[WIFISDR_REG_END_ERR / 4];
    }

    info->pll_locked        = (sr & WIFISDR_SR_PLL_LOCKED) != 0;
    info->crc_mismatch      = (sr & WIFISDR_SR_CRC_MISMATCH) != 0;
    info->frame_active      = (sr & WIFISDR_SR_FRAME_ACTIVE) != 0;
    info->frame_count       = fcnt;
    info->sequence_id       = seq;
    info->raw_pins          = (uint16_t)(pins & 0xFFFFu);
    info->reorder_lost      = (uint16_t)((reorder_diag >> 16) & 0xFFFFu);
    info->reorder_discarded = (uint16_t)(reorder_diag & 0xFFFFu);
    info->lane1_framing_err = (uint8_t)((link_errs >> 24) & 0xFFu);
    info->lane0_framing_err = (uint8_t)((link_errs >> 16) & 0xFFu);
    info->lane1_csum_err    = (uint8_t)((link_errs >> 8) & 0xFFu);
    info->lane0_csum_err    = (uint8_t)(link_errs & 0xFFu);
    info->fifo_overflow     = ((fifo_diag >> 31) & 1u) != 0;
    info->drop_count        = (fifo_diag & 0x00FFFFFFu);
    info->phase_steps       = (int16_t)(phase_ctrl & 0xFFFFu);
    info->ps_busy           = ((phase_ctrl >> 16) & 1u) != 0;
    info->lane0_data_late   = (uint8_t)(data_late & 0xFFu);
    info->lane1_data_late   = (uint8_t)((data_late >> 8) & 0xFFu);
    info->lane0_end_err     = (uint16_t)(end_errs & 0xFFFFu);
    info->lane1_end_err     = (uint16_t)((end_errs >> 16) & 0xFFFFu);

    if (!(cr & WIFISDR_CR_TEST_MODE_EN)) {
        info->current_mode = WIFISDR_MODE_LIVE;
    } else {
        uint32_t sel = (cr & WIFISDR_CR_TEST_MODE_MASK) >> WIFISDR_CR_TEST_MODE_SHIFT;
        if (sel == 0) info->current_mode = WIFISDR_MODE_RAMP;
        else if (sel == 1) info->current_mode = WIFISDR_MODE_CW_TONE;
        else info->current_mode = WIFISDR_MODE_PRBS;
    }
    info->rate_div = (uint8_t)((cr & WIFISDR_CR_RATE_DIV_MASK) >> WIFISDR_CR_RATE_DIV_SHIFT);
    return 0;
}

int wifisdr_ctrl_get_pins(wifisdr_ctrl_t *ctx, uint16_t *pins) {
    if (!ctx || !pins) return -1;
    if (ctx->is_mock) {
        *pins = 0;
        return 0;
    }
    *pins = (uint16_t)(ctx->regs[WIFISDR_REG_RAW_PINS / 4] & 0xFFFFu);
    return 0;
}

int wifisdr_ctrl_esp_reset(wifisdr_ctrl_t *ctx, bool assert_reset) {
    if (!ctx) return -1;
    if (ctx->is_mock) {
        if (assert_reset) {
            ctx->mock_cr &= ~WIFISDR_CR_ESP_RST_N;
        } else {
            ctx->mock_cr |= WIFISDR_CR_ESP_RST_N;
        }
        return 0;
    }

    uint32_t cr = ctx->regs[WIFISDR_REG_CR / 4];
    if (assert_reset) {
        cr &= ~WIFISDR_CR_ESP_RST_N; /* Pull EN low: active reset */
    } else {
        cr |= WIFISDR_CR_ESP_RST_N;  /* Drive EN high: running */
    }
    ctx->regs[WIFISDR_REG_CR / 4] = cr;
    return 0;
}

int wifisdr_ctrl_esp_pulse_reset(wifisdr_ctrl_t *ctx, uint32_t pulse_ms) {
    if (!ctx) return -1;
    if (pulse_ms == 0) pulse_ms = 50;

    /* 1. Assert reset (pull EN low) */
    wifisdr_ctrl_esp_reset(ctx, true);

    /* 2. Wait specified pulse duration */
    usleep(pulse_ms * 1000);

    /* 3. Release reset (drive EN high) */
    wifisdr_ctrl_esp_reset(ctx, false);
    return 0;
}

int wifisdr_ctrl_esp_boot(wifisdr_ctrl_t *ctx, bool assert_boot) {
    if (!ctx) return -1;
    if (ctx->is_mock) {
        if (assert_boot) {
            ctx->mock_cr &= ~WIFISDR_CR_ESP_BOOT_N;
        } else {
            ctx->mock_cr |= WIFISDR_CR_ESP_BOOT_N;
        }
        return 0;
    }

    uint32_t cr = ctx->regs[WIFISDR_REG_CR / 4];
    if (assert_boot) {
        cr &= ~WIFISDR_CR_ESP_BOOT_N; /* Pull GPIO 0 low: bootloader mode */
    } else {
        cr |= WIFISDR_CR_ESP_BOOT_N;  /* Drive GPIO 0 high: normal run */
    }
    ctx->regs[WIFISDR_REG_CR / 4] = cr;
    return 0;
}

int wifisdr_ctrl_esp_enter_bootloader(wifisdr_ctrl_t *ctx) {
    if (!ctx) return -1;

    /* 1. Pull GPIO 0 LOW */
    wifisdr_ctrl_esp_boot(ctx, true);
    usleep(20000); // 20 ms

    /* 2. Pull EN LOW (assert reset) */
    wifisdr_ctrl_esp_reset(ctx, true);
    usleep(100000); // 100 ms

    /* 3. Release EN HIGH (ESP32 boots with GPIO 0 LOW -> enters ROM bootloader) */
    wifisdr_ctrl_esp_reset(ctx, false);
    usleep(100000); // 100 ms

    /* 4. Release GPIO 0 HIGH (normal default pin level) */
    wifisdr_ctrl_esp_boot(ctx, false);
    usleep(50000); // 50 ms

    return 0;
}

int wifisdr_ctrl_phase_step(wifisdr_ctrl_t *ctx, bool inc) {
    if (!ctx) return -1;
    if (ctx->is_mock) return 0;

    /* Wait until not busy */
    int timeout = 1000;
    while ((ctx->regs[WIFISDR_REG_PHASE_CTRL / 4] & (1u << 16)) && --timeout > 0) {
        usleep(10);
    }
    if (timeout <= 0) return -2;

    /* Issue step pulse (bit 0 = pulse, bit 1 = inc/dec) */
    uint32_t val = (1u << 0) | ((inc ? 1u : 0u) << 1);
    ctx->regs[WIFISDR_REG_PHASE_CTRL / 4] = val;

    /* Wait for completion */
    timeout = 1000;
    while ((ctx->regs[WIFISDR_REG_PHASE_CTRL / 4] & (1u << 16)) && --timeout > 0) {
        usleep(10);
    }
    return (timeout > 0) ? 0 : -3;
}

int wifisdr_ctrl_phase_reset(wifisdr_ctrl_t *ctx) {
    if (!ctx) return -1;
    if (ctx->is_mock) return 0;
    ctx->regs[WIFISDR_REG_PHASE_CTRL / 4] = (1u << 2);
    return 0;
}

int wifisdr_ctrl_set_data_late(wifisdr_ctrl_t *ctx, uint8_t lane0, uint8_t lane1) {
    if (!ctx) return -1;
    if (ctx->is_mock) return 0;
    ctx->regs[WIFISDR_REG_DATA_LATE / 4] = ((uint32_t)lane1 << 8) | (uint32_t)lane0;
    return 0;
}

int wifisdr_ctrl_get_pin_err(wifisdr_ctrl_t *ctx, unsigned lane, unsigned pin, uint32_t *err_cnt) {
    if (!ctx || !err_cnt) return -1;
    if (ctx->is_mock) {
        *err_cnt = 0;
        return 0;
    }
    uint32_t sel = ((lane & 1u) << 3) | (pin & 7u);
    ctx->regs[WIFISDR_REG_PIN_ERR / 4] = sel;
    *err_cnt = ctx->regs[WIFISDR_REG_PIN_ERR / 4];
    return 0;
}
