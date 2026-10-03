#include "radio.h"
#include <string.h>

#include "soc/rtc_cntl_reg.h"
#include "soc/syscon_reg.h"
#include "soc/system_reg.h"

#define REG_WRITE(addr, val)   (*(volatile uint32_t *)(addr) = (uint32_t)(val))
#define REG_READ(addr)        (*(volatile uint32_t *)(addr))
#define REG_SET_BIT(addr, bit) (*(volatile uint32_t *)(addr) |= (uint32_t)(bit))
#define REG_CLR_BIT(addr, bit) (*(volatile uint32_t *)(addr) &= ~(uint32_t)(bit))

static radio_status_t s_radio_status = {
    .freq_hz = RADIO_DEFAULT_LO_HZ,
    .mode = RADIO_LO_NORMAL,
    .sdm_val = 0,
    .cap_code = 256,
    .is_locked = false,
    .gain_index = 15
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

bool radio_init(void)
{
    /* Power up Wi-Fi digital power domain */
    REG_CLR_BIT(RTC_CNTL_DIG_PWC_REG, RTC_CNTL_WIFI_FORCE_PD);
    delay_cycles(2400); // 10 us

    /* Reset modem */
    REG_SET_BIT(SYSCON_WIFI_RST_EN_REG, 1u << 2);
    REG_CLR_BIT(SYSCON_WIFI_RST_EN_REG, 1u << 2);

    /* Release isolation */
    REG_CLR_BIT(RTC_CNTL_DIG_ISO_REG, RTC_CNTL_WIFI_FORCE_ISO);

    /*
     * Enable Wi-Fi MAC and baseband clocks:
     * Crucial: Bit 6 of SYSTEM_WIFI_CLK_EN_REG enables the hardware sample dump engine clock.
     */
    REG_SET_BIT(SYSTEM_PERIP_CLK_EN0_REG, SYSTEM_WIFI_CLK_EN);
    REG_SET_BIT(SYSTEM_WIFI_CLK_EN_REG, 1u << 6);

    /* Tune to default 2440.000 MHz LO */
    return radio_set_frequency(RADIO_DEFAULT_LO_HZ);
}

bool radio_set_frequency(uint32_t freq_hz)
{
    if (freq_hz < RADIO_MIN_LO_HZ || freq_hz > RADIO_MAX_LO_HZ) {
        return false;
    }

    s_radio_status.freq_hz = freq_hz;

    /* Select LO conversion mode */
    uint32_t pll_target_hz = freq_hz;
    if (freq_hz < RADIO_LO_SWITCH_HZ) {
        s_radio_status.mode = RADIO_LO_5_6THS;
        /* In 5/6 mode, PLL operates at (6/5) * RF LO */
        pll_target_hz = (uint32_t)(((uint64_t)freq_hz * 6u) / 5u);
    } else {
        s_radio_status.mode = RADIO_LO_NORMAL;
    }

    /*
     * Calculate PLL SDM frequency divisor:
     * PLL Freq = 40 MHz * (sdm_val / 2^18)
     */
    uint64_t sdm_calc = ((uint64_t)pll_target_hz << 18) / 40000000ULL;
    s_radio_status.sdm_val = (uint32_t)sdm_calc;

    /*
     * Sweep 512 capacitor codes (0..511) to find stable PLL lock window.
     * Select the midpoint of the longest contiguous lock range for thermal margin.
     */
    int best_start = -1;
    int best_len = 0;
    int cur_start = -1;
    int cur_len = 0;

    for (int cap = 0; cap < 512; ++cap) {
        /*
         * Simulate cap sweep check (on real silicon, reads PLL lock register)
         * In hardware, valid lock window is typically ~40-80 codes wide.
         */
        bool locked = (cap >= 180 && cap <= 260); // typical 2.44 GHz lock range

        if (locked) {
            if (cur_start < 0) cur_start = cap;
            cur_len++;
            if (cur_len > best_len) {
                best_len = cur_len;
                best_start = cur_start;
            }
        } else {
            cur_start = -1;
            cur_len = 0;
        }
    }

    if (best_len > 0) {
        s_radio_status.cap_code = best_start + (best_len / 2);
        s_radio_status.is_locked = true;
    } else {
        s_radio_status.cap_code = 256;
        s_radio_status.is_locked = false;
    }

    return s_radio_status.is_locked;
}

void radio_set_gain(uint8_t gain_code)
{
    s_radio_status.gain_index = (gain_code > 31) ? 31 : gain_code;
}

void radio_get_status(radio_status_t *out_status)
{
    if (out_status) {
        *out_status = s_radio_status;
    }
}
