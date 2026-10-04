#include <stdint.h>
#include <stdbool.h>
#include <string.h>

#include "link.h"
#include "radio.h"
#include "capture.h"

#include "soc/gpio_reg.h"
#include "soc/gpio_sig_map.h"
#include "soc/io_mux_reg.h"
#include "soc/system_reg.h"

#include "soc/soc.h"

#include "driver/gpio.h"
#include "driver/dedic_gpio.h"
#include "esp_check.h"

#include "esp_rom_gpio.h"

extern void clock_out_init(void);

/* Dedicated GPIO mapping table for 16 link data lines */
static const uint8_t s_all_gpios[16] = {
    4, 5, 6, 7, 15, 16, 17, 18,    /* Lane 0: bits 0..7 */
    3, 46, 9, 10, 11, 12, 13, 14   /* Lane 1: bits 8..15 */
};

/* Dedicated-GPIO output matrix signal indices */
static const uint16_t s_all_signals[16] = {
    PRO_ALONEGPIO_OUT0_IDX, PRO_ALONEGPIO_OUT1_IDX,
    PRO_ALONEGPIO_OUT2_IDX, PRO_ALONEGPIO_OUT3_IDX,
    PRO_ALONEGPIO_OUT4_IDX, PRO_ALONEGPIO_OUT5_IDX,
    PRO_ALONEGPIO_OUT6_IDX, PRO_ALONEGPIO_OUT7_IDX,
    CORE1_GPIO_OUT0_IDX, CORE1_GPIO_OUT1_IDX,
    CORE1_GPIO_OUT2_IDX, CORE1_GPIO_OUT3_IDX,
    CORE1_GPIO_OUT4_IDX, CORE1_GPIO_OUT5_IDX,
    CORE1_GPIO_OUT6_IDX, CORE1_GPIO_OUT7_IDX
};

#include "driver/rtc_io.h"

void link_gpio_init(void)
{
    for (int i = 0; i < 16; ++i) {
        uint8_t pin = s_all_gpios[i];
        if (rtc_gpio_is_valid_gpio((gpio_num_t)pin)) {
            rtc_gpio_deinit((gpio_num_t)pin);
        }
        gpio_reset_pin((gpio_num_t)pin);
        gpio_set_direction((gpio_num_t)pin, GPIO_MODE_OUTPUT);
        gpio_set_pull_mode((gpio_num_t)pin, GPIO_FLOATING);
        gpio_set_drive_capability((gpio_num_t)pin, GPIO_DRIVE_CAP_3);
    }
    link_gpio_set_mode(false);
    link_gpio_write_all(0x0000);

    uint16_t readback = 0;
    for (int i = 0; i < 16; ++i) {
        readback |= (gpio_get_level((gpio_num_t)s_all_gpios[i]) << i);
    }
    printf("[WiFiSDR] SIG_GPIO_OUT_IDX=%d, ESP internal pin readback: 0x%04X\n", SIG_GPIO_OUT_IDX, readback);
}

void link_gpio_set_mode(bool dedicated)
{
    for (int i = 0; i < 16; ++i) {
        if (dedicated) {
            esp_rom_gpio_connect_out_signal(s_all_gpios[i], s_all_signals[i], false, false);
        } else {
            esp_rom_gpio_connect_out_signal(s_all_gpios[i], SIG_GPIO_OUT_IDX, false, false);
        }
    }
}

void link_gpio_write_all(uint16_t pin_word)
{
    for (int i = 0; i < 16; ++i) {
        gpio_set_level((gpio_num_t)s_all_gpios[i], (pin_word >> i) & 1);
    }
}

void link_gpio_write_lane0(uint8_t val)
{
    uint32_t mask = 0xFF;
    __asm__ __volatile__("ee.wr_mask_gpio_out %0, %1" :: "r"(val), "r"(mask));
}

void link_gpio_write_lane1(uint8_t val)
{
    uint32_t mask = 0xFF;
    __asm__ __volatile__("ee.wr_mask_gpio_out %0, %1" :: "r"(val), "r"(mask));
}

#include <stdio.h>
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "esp_task_wdt.h"

/* Core 1 Task */
static void core1_task(void *pvParameters)
{
    printf("[WiFiSDR] Core 1 capture task started\n");
    capture_core1_run();
    vTaskDelete(NULL);
}

/* Application Main Entry Point (Core 0) */
void app_main(void)
{
#if CONFIG_ESP_TASK_WDT_EN
    /* Deinitialize task watchdog if enabled to allow 100% CPU utilization on both cores */
    esp_task_wdt_deinit();
#endif

    printf("\n========================================\n");
    printf(" WiFiSDR ESP32-S3 Dual-Core Firmware\n");
    printf("========================================\n");

    /* 1. Initialize link GPIOs in standard output mode (Drive 3, 40mA) */
    link_gpio_init();
    printf("[WiFiSDR] 16-bit link GPIOs initialized (Standard Output, Drive 3, 40mA)\n");

    /* 2. Initialize continuous 20 MHz forwarded clock on GPIO 41 */
    clock_out_init();
    printf("[WiFiSDR] Forwarded clock (20 MHz) on GPIO 41 initialized\n");

    /* 3. Initialize Wi-Fi baseband radio & PLL */
    radio_init();
    printf("[WiFiSDR] Baseband radio initialized\n");

    /* 4. Initialize capture buffers (enters STANDBY / OFF state) */
    capture_init();
    printf("[WiFiSDR] Capture buffers initialized (STANDBY mode)\n");

    /* 5. Start Core 1 capture task pinned to Core 1 */
    xTaskCreatePinnedToCore(
        core1_task,
        "core1_tx",
        8192,
        NULL,
        configMAX_PRIORITIES - 1,
        NULL,
        1
    );

    /* 6. Run Core 0 streaming loop (listens on UART / console for START command) */
    printf("[WiFiSDR] Core 0 ready. Waiting for START command...\n");
    capture_core0_run();
}
