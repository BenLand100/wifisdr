#include "radio.h"
#include <string.h>
#include <stdio.h>

#include "soc/rtc_cntl_reg.h"
#include "soc/syscon_reg.h"
#include "soc/system_reg.h"
#include "soc/soc.h"
#include "esp_rom_regi2c.h"
#include "esp_phy_init.h"

/* Undocumented Radio & Modem Registers */
#define RFPLL_OWNER_REG       0x6000E0C4u  /* bit 25 software RFPLL control */
#define BB_ENABLE_REG         0x6002600Cu  /* bit 1 BB enable, bits 2..3 width, bit 28 MAC BB */
#define AGC_CTRL_REG          0x6001C01Cu
#define AGC_GAIN_FORCE_REG    0x6001C02Cu  /* bits 24..30 gain selector, bit 23 force */
#define AGC_DISABLE_REG       0x6001C034u
#define AGC_RX_FORCE_REG      0x6001C080u
#define IQ_CORRECTION_REG     0x6000607Cu  /* receive I/Q amplitude and phase correction */
#define FE_WIDTH_REG          0x60006100u  /* bits 16..21 analog channel width */
#define PBUS_CTRL_REG         0x60006104u  /* bit 0 software owner, bit 1 write strobe */
#define PBUS_MODE_REG         0x6000610Cu
#define PBUS_STATUS_REG       0x60006110u  /* bit 31 busy, bits 14..15 RX force */
#define PBUS_BB_GAIN_REG      0x60006118u  /* bits 9..17 current baseband gain */
#define PBUS_RF_GAIN_REG      0x6000611Cu  /* bits 18..26 current RF gain */

/* Analog (regi2c) Blocks & Registers */
#define I2C_RFPLL             0x62
#define I2C_SDM               0x63
#define I2C_CKGEN             0x65
#define I2C_BB_FILTER         0x67

#define CKGEN_5_6_BIT         0x10u
#define PBUS_TIMEOUT_CYCLES   24000u

static radio_status_t s_radio_status = {
    .freq_hz = RADIO_DEFAULT_LO_HZ,
    .pll_hz = RADIO_DEFAULT_LO_HZ,
    .mode = RADIO_LO_NORMAL,
    .sdm_val = 0,
    .cap_code = 256,
    .cap_min = 0,
    .cap_max = 0,
    .cap_width = 0,
    .is_locked = false,
    .gain_index = 48,
    .rf_gain = 0,
    .bb_gain = 0
};

static void delay_cycles(uint32_t cycles)
{
    uint32_t start;
    __asm__ __volatile__("rsr %0, ccount" : "=a"(start));
    while (1) {
        uint32_t cur;
        __asm__ __volatile__("rsr %0, ccount" : "=a"(cur));
        if (cur - start >= cycles) break;
    }
}

static inline void delay_us(uint32_t us)
{
    delay_cycles(us * 240u); // At 240 MHz CPU clock
}

#include "esp_private/regi2c_ctrl.h"

/* Analog regi2c primitives */
static inline uint8_t analog_read(uint8_t block, uint8_t reg)
{
    return regi2c_ctrl_read_reg(block, 1, reg);
}

static inline void analog_write(uint8_t block, uint8_t reg, uint8_t value)
{
    regi2c_ctrl_write_reg(block, 1, reg, value);
}

static inline void analog_write_bits(uint8_t block, uint8_t reg, uint8_t mask, uint8_t value)
{
    uint8_t old = analog_read(block, reg);
    analog_write(block, reg, (uint8_t)((old & ~mask) | (value & mask)));
}

/* Capacitor bank programming */
static inline void set_pll_capacitor(unsigned cap)
{
    analog_write(I2C_RFPLL, 1, (uint8_t)cap);
    analog_write_bits(I2C_RFPLL, 2, 0x10, (uint8_t)((cap >> 8) << 4));
}

static inline void set_pll_manual_capacitor(bool manual)
{
    analog_write_bits(I2C_RFPLL, 11, 0x40, manual ? 0x40 : 0);
}

/* PBUS analog register write */
static bool pbus_write(unsigned block, unsigned index, unsigned value)
{
    uint32_t fields = ((value & 511u) << 6) | ((block & 15u) << 2) | ((index & 3u) << 15);
    REG_WRITE(PBUS_CTRL_REG, (REG_READ(PBUS_CTRL_REG) & 0xFFFE0001u) | (fields & 0x1FFFCu) | 2u);
    uint32_t start;
    __asm__ volatile("rsr %0, ccount" : "=a"(start));
    while (REG_READ(PBUS_STATUS_REG) & 0x80000000u) {
        uint32_t cur;
        __asm__ volatile("rsr %0, ccount" : "=a"(cur));
        if (cur - start > PBUS_TIMEOUT_CYCLES) {
            REG_WRITE(PBUS_CTRL_REG, REG_READ(PBUS_CTRL_REG) & ~2u);
            return false;
        }
    }
    REG_WRITE(PBUS_CTRL_REG, REG_READ(PBUS_CTRL_REG) & ~2u);
    return true;
}

bool radio_init(void)
{
    /* 1. Power up Wi-Fi digital power domain */
    REG_CLR_BIT(RTC_CNTL_DIG_PWC_REG, RTC_CNTL_WIFI_FORCE_PD);
    delay_us(10);

    /* 2. Reset modem */
    REG_SET_BIT(SYSCON_WIFI_RST_EN_REG, 1u << 2);
    REG_CLR_BIT(SYSCON_WIFI_RST_EN_REG, 1u << 2);

    /* 3. Release isolation */
    REG_CLR_BIT(RTC_CNTL_DIG_ISO_REG, RTC_CNTL_WIFI_FORCE_ISO);

    /* 4. Enable Wi-Fi MAC and baseband clocks */
    REG_SET_BIT(SYSTEM_PERIP_CLK_EN0_REG, SYSTEM_WIFI_CLK_EN);
    REG_SET_BIT(SYSTEM_WIFI_CLK_EN_REG, 1u << 6);

    /* 5. Initialize and calibrate Wi-Fi PHY */
    esp_phy_enable(PHY_MODEM_WIFI);

    /* 6. Ensure MAC clock (bit 6) for sample dump engine remains enabled */
    REG_SET_BIT(SYSTEM_WIFI_CLK_EN_REG, 1u << 6);

    /* 7. Tune to default 2440.000 MHz LO */
    return radio_set_frequency(RADIO_DEFAULT_LO_HZ);
}

bool radio_set_frequency(uint32_t freq_hz)
{
    if (freq_hz < RADIO_MIN_LO_HZ || freq_hz > RADIO_MAX_LO_HZ) {
        return false;
    }

    enum radio_lo_mode mode;
    uint32_t step_hz;
    if (freq_hz < RADIO_LO_SWITCH_HZ) {
        mode = RADIO_LO_5_6THS;
        step_hz = 25000000u;
    } else {
        mode = RADIO_LO_NORMAL;
        step_hz = 30000000u;
    }

    /* LO = step_hz * (32 + W/65536) */
    uint64_t scaled = ((uint64_t)freq_hz * 65536ULL + step_hz / 2ULL) / step_hz;
    uint32_t sdm_val = (uint32_t)(scaled - 32ULL * 65536ULL);
    uint32_t pll_hz = (uint32_t)((30000000ULL * scaled + 32768ULL) / 65536ULL);
    uint32_t effective_lo = (uint32_t)((step_hz * scaled + 32768ULL) / 65536ULL);

    /* 1. Calibrate in normal conversion mode (bit 4 clear) */
    analog_write_bits(I2C_CKGEN, 0, CKGEN_5_6_BIT, 0);

    /* 2. Take software ownership of RFPLL */
    REG_WRITE(RFPLL_OWNER_REG, REG_READ(RFPLL_OWNER_REG) | (1u << 25));
    set_pll_manual_capacitor(false);

    /* 3. Program SDM fractional word into I2C_SDM (0x63) */
    analog_write(I2C_SDM, 0, 0x07);
    analog_write(I2C_SDM, 3, (uint8_t)(sdm_val >> 16));
    analog_write(I2C_SDM, 4, (uint8_t)(sdm_val >> 8));
    analog_write(I2C_SDM, 5, (uint8_t)sdm_val);
    analog_write(I2C_SDM, 0, 0x17);

    /* 4. Trigger PLL calibration */
    analog_write_bits(I2C_RFPLL, 0, 0x40, 0x40);
    analog_write_bits(I2C_RFPLL, 0, 0x20, 0x00);
    analog_write_bits(I2C_RFPLL, 0, 0x20, 0x20);
    analog_write_bits(I2C_RFPLL, 0, 0x40, 0x00);

    /* 5. Wait for PLL calibration completion (poll register 7 bit 1) */
    bool calibrated = false;
    for (unsigned poll = 0; poll < 100 && !calibrated; poll++) {
        delay_us(20);
        calibrated = (analog_read(I2C_RFPLL, 7) & 2) != 0;
    }
    if (!calibrated) {
        return false;
    }
    delay_us(5);

    /* 6. Locate contiguous lock window: fast local search if already locked, else full sweep */
    set_pll_manual_capacitor(true);
    unsigned run_start = 0, run_length = 0, best_start = 0, best_length = 0;

    int search_min = 0;
    int search_max = 511;
    bool fast_search = false;

    if (s_radio_status.is_locked && s_radio_status.mode == mode) {
        int center = (int)s_radio_status.cap_code;
        search_min = center - 16;
        if (search_min < 0) search_min = 0;
        search_max = center + 16;
        if (search_max > 511) search_max = 511;
        fast_search = true;
    }

    for (int cap = search_min; cap <= search_max; cap++) {
        set_pll_capacitor((unsigned)cap);
        delay_us(20);
        bool locked = ((analog_read(I2C_RFPLL, 12) >> 2) & 3) == 0;
        if (!locked) {
            run_length = 0;
            continue;
        }
        if (run_length++ == 0) {
            run_start = (unsigned)cap;
        }
        if (run_length > best_length) {
            best_start = run_start;
            best_length = run_length;
        }
    }

    /* Fall back to full 512-code sweep if fast search found insufficient window */
    if (fast_search && best_length < 5) {
        run_start = 0;
        run_length = 0;
        best_start = 0;
        best_length = 0;
        for (unsigned cap = 0; cap < 512; cap++) {
            set_pll_capacitor(cap);
            delay_us(20);
            bool locked = ((analog_read(I2C_RFPLL, 12) >> 2) & 3) == 0;
            if (!locked) {
                run_length = 0;
                continue;
            }
            if (run_length++ == 0) {
                run_start = cap;
            }
            if (run_length > best_length) {
                best_start = run_start;
                best_length = run_length;
            }
        }
    }

    if (best_length == 0) {
        return false;
    }

    /* 7. Center operating capacitor at the exact midpoint of the lock window */
    unsigned best_cap = best_start + (best_length - 1) / 2;
    set_pll_capacitor(best_cap);
    set_pll_manual_capacitor(true);

    /* 8. Configure baseband, AGC, and analog gain stages */
    /* Set 40 MHz channel width */
    REG_WRITE(FE_WIDTH_REG, (REG_READ(FE_WIDTH_REG) & ~0x003F0000u) | 0x00120000u);
    REG_WRITE(BB_ENABLE_REG, (REG_READ(BB_ENABLE_REG) & ~0xCu) | 0x4u);

    /* Enable baseband */
    REG_WRITE(BB_ENABLE_REG, REG_READ(BB_ENABLE_REG) | 0x10000000u);
    REG_WRITE(BB_ENABLE_REG, REG_READ(BB_ENABLE_REG) & ~2u);
    delay_us(1);
    REG_WRITE(BB_ENABLE_REG, REG_READ(BB_ENABLE_REG) | 2u);

    /* Disable Wi-Fi AGC and force RX gain */
    REG_WRITE(AGC_CTRL_REG, (REG_READ(AGC_CTRL_REG) & 0xFF00FFFFu) | 0x007F0000u);
    REG_WRITE(AGC_DISABLE_REG, REG_READ(AGC_DISABLE_REG) | 0x80u);
    REG_WRITE(AGC_RX_FORCE_REG, REG_READ(AGC_RX_FORCE_REG) | 1u);
    REG_WRITE(AGC_GAIN_FORCE_REG, (REG_READ(AGC_GAIN_FORCE_REG) & 0x007FFFFFu) |
                                  ((uint32_t)s_radio_status.gain_index << 24) | 0x00800000u);
    REG_WRITE(PBUS_STATUS_REG, REG_READ(PBUS_STATUS_REG) | 0xC000u);

    /* Set 40 MHz baseband RC filter */
    analog_write(I2C_BB_FILTER, 6, 0);
    analog_write(I2C_BB_FILTER, 7, 0);

    /* Let forced gain settle, read back hardware values and take PBUS control */
    delay_us(100);
    unsigned bb = (REG_READ(PBUS_BB_GAIN_REG) >> 9) & 511u;
    unsigned rf = (REG_READ(PBUS_RF_GAIN_REG) >> 18) & 511u;

    REG_WRITE(PBUS_MODE_REG, REG_READ(PBUS_MODE_REG) & ~0x08000000u);
    REG_WRITE(PBUS_CTRL_REG, REG_READ(PBUS_CTRL_REG) | 1u);
    REG_WRITE(BB_ENABLE_REG, REG_READ(BB_ENABLE_REG) | 2u);

    /* Write PBUS receive-only power stages */
    pbus_write(4, 1, 0);
    pbus_write(5, 1, 0);
    pbus_write(0, 1, 0x184);
    pbus_write(1, 1, 0x189);
    pbus_write(1, 2, rf);
    pbus_write(0, 1, bb);

    /* 9. Apply final 5/6 conversion bit if needed */
    uint8_t ckgen_mode = (mode == RADIO_LO_5_6THS) ? CKGEN_5_6_BIT : 0;
    analog_write_bits(I2C_CKGEN, 0, CKGEN_5_6_BIT, ckgen_mode);
    delay_us(3000); // 3 ms settling time

    /* 10. Update status struct */
    s_radio_status.freq_hz = effective_lo;
    s_radio_status.pll_hz = pll_hz;
    s_radio_status.mode = mode;
    s_radio_status.sdm_val = sdm_val;
    s_radio_status.cap_code = (uint16_t)best_cap;
    s_radio_status.cap_min = (uint16_t)best_start;
    s_radio_status.cap_max = (uint16_t)(best_start + best_length - 1);
    s_radio_status.cap_width = (uint16_t)best_length;
    s_radio_status.is_locked = true;
    s_radio_status.rf_gain = (uint16_t)rf;
    s_radio_status.bb_gain = (uint16_t)bb;

    return true;
}

void radio_set_gain(uint8_t gain_code)
{
    s_radio_status.gain_index = (gain_code > 63) ? 63 : gain_code;

    /* Temporarily release PBUS software control so AGC can update hardware registers */
    REG_WRITE(PBUS_CTRL_REG, REG_READ(PBUS_CTRL_REG) & ~1u);

    /* Re-force AGC with new gain code */
    REG_WRITE(AGC_GAIN_FORCE_REG, (REG_READ(AGC_GAIN_FORCE_REG) & 0x007FFFFFu) |
                                  ((uint32_t)s_radio_status.gain_index << 24) | 0x00800000u);
    REG_WRITE(PBUS_STATUS_REG, REG_READ(PBUS_STATUS_REG) | 0xC000u);
    delay_us(100);

    unsigned bb = (REG_READ(PBUS_BB_GAIN_REG) >> 9) & 511u;
    unsigned rf = (REG_READ(PBUS_RF_GAIN_REG) >> 18) & 511u;

    /* Retake PBUS software control and ensure baseband is enabled */
    REG_WRITE(PBUS_MODE_REG, REG_READ(PBUS_MODE_REG) & ~0x08000000u);
    REG_WRITE(PBUS_CTRL_REG, REG_READ(PBUS_CTRL_REG) | 1u);
    REG_WRITE(BB_ENABLE_REG, REG_READ(BB_ENABLE_REG) | 2u);

    pbus_write(1, 2, rf);
    pbus_write(0, 1, bb);

    s_radio_status.rf_gain = (uint16_t)rf;
    s_radio_status.bb_gain = (uint16_t)bb;
}

void radio_get_status(radio_status_t *out_status)
{
    if (out_status) {
        *out_status = s_radio_status;
    }
}
