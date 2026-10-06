#ifndef WIFISDR_RADIO_H
#define WIFISDR_RADIO_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * WiFiSDR: ESP32-S3 Radio Control & Frequency Tuning
 *
 * Frequency Range:
 *   - Normal Mode: 2210 MHz – 2790 MHz
 *   - 5/6 LO Mode: 1842 MHz – 2210 MHz
 * Nominal Center LO: 2440.000 MHz (Channel 7 center, covering 2400-2480 MHz)
 */

#define RADIO_DEFAULT_LO_HZ   2440000000u
#define RADIO_MIN_LO_HZ       1841666667u
#define RADIO_MAX_LO_HZ       2790000000u
#define RADIO_LO_SWITCH_HZ    2210000000u

enum radio_lo_mode {
    RADIO_LO_NORMAL = 0,
    RADIO_LO_5_6THS = 1
};

typedef struct {
    uint32_t freq_hz;       /* Effective receive LO in Hz */
    uint32_t pll_hz;        /* Normal PLL coordinate in Hz */
    enum radio_lo_mode mode;/* Normal (0) or 5/6 LO mode (1) */
    uint32_t sdm_val;       /* 24-bit SDM divisor word */
    uint16_t cap_code;      /* Median locked capacitor code (0..511) */
    uint16_t cap_min;       /* Lowest locked capacitor code */
    uint16_t cap_max;       /* Highest locked capacitor code */
    uint16_t cap_width;     /* Width of lock window in codes */
    bool is_locked;         /* True if PLL locked with valid window */
    uint8_t gain_index;     /* Gain selector index (0..63) */
    uint16_t rf_gain;       /* Hardware RF gain stage code */
    uint16_t bb_gain;       /* Hardware Baseband gain stage code */
} radio_status_t;

/**
 * @brief Initialize modem power, enable Wi-Fi clocks, and calibrate the RF PHY.
 */
bool radio_init(void);

/**
 * @brief Tune the RF PLL to the requested frequency in Hz.
 * Sweeps the 512-code capacitor bank and selects the median locked capacitor setting.
 * @param freq_hz Target LO frequency in Hz (1841666667 to 2790000000).
 * @return true if PLL locked successfully, false otherwise.
 */
bool radio_set_frequency(uint32_t freq_hz);

/**
 * @brief Set the analog receive gain stages (RF LNA and Baseband PGA).
 * @param gain_code Gain table index (0..63).
 */
void radio_set_gain(uint8_t gain_code);

/**
 * @brief Read back current radio operational status.
 */
void radio_get_status(radio_status_t *out_status);

#ifdef __cplusplus
}
#endif

#endif /* WIFISDR_RADIO_H */
