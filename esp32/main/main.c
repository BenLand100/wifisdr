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

extern void clock_out_init(void);

/* Dedicated GPIO mapping table for 16 link data lines */
static const uint8_t s_lane0_gpios[8] = {4, 5, 6, 7, 15, 16, 17, 18};
static const uint8_t s_lane1_gpios[8] = {3, 46, 9, 10, 11, 12, 13, 14};

/* Dedicated-GPIO output matrix signal indices */
static const uint16_t s_lane0_signals[8] = {
    PRO_ALONEGPIO_OUT0_IDX, PRO_ALONEGPIO_OUT1_IDX,
    PRO_ALONEGPIO_OUT2_IDX, PRO_ALONEGPIO_OUT3_IDX,
    PRO_ALONEGPIO_OUT4_IDX, PRO_ALONEGPIO_OUT5_IDX,
    PRO_ALONEGPIO_OUT6_IDX, PRO_ALONEGPIO_OUT7_IDX
};

static const uint16_t s_lane1_signals[8] = {
    CORE1_GPIO_OUT0_IDX, CORE1_GPIO_OUT1_IDX,
    CORE1_GPIO_OUT2_IDX, CORE1_GPIO_OUT3_IDX,
    CORE1_GPIO_OUT4_IDX, CORE1_GPIO_OUT5_IDX,
    CORE1_GPIO_OUT6_IDX, CORE1_GPIO_OUT7_IDX
};

static void setup_dedicated_gpios(void)
{
    /* Configure Lane 0 pins (Core 0 dedicated GPIOs) with maximum drive strength (Drive 3) */
    for (int i = 0; i < 8; ++i) {
        uint8_t pin = s_lane0_gpios[i];
        if (pin < 32) {
            REG_WRITE(PERIPHS_IO_MUX_GPIO0_U + (4 * pin), (PIN_FUNC_GPIO << MCU_SEL_S) | (3u << FUN_DRV_S));
            REG_WRITE(GPIO_FUNC0_OUT_SEL_CFG_REG + (4 * pin), s_lane0_signals[i] | GPIO_FUNC0_OEN_SEL);
            REG_WRITE(GPIO_ENABLE_W1TS_REG, 1u << pin);
        } else {
            REG_WRITE(PERIPHS_IO_MUX_GPIO0_U + (4 * pin), (PIN_FUNC_GPIO << MCU_SEL_S) | (3u << FUN_DRV_S));
            REG_WRITE(GPIO_FUNC0_OUT_SEL_CFG_REG + (4 * pin), s_lane0_signals[i] | GPIO_FUNC0_OEN_SEL);
            REG_WRITE(GPIO_ENABLE1_W1TS_REG, 1u << (pin - 32));
        }
    }

    /* Configure Lane 1 pins (Core 1 dedicated GPIOs) with maximum drive strength (Drive 3) */
    for (int i = 0; i < 8; ++i) {
        uint8_t pin = s_lane1_gpios[i];
        if (pin < 32) {
            REG_WRITE(PERIPHS_IO_MUX_GPIO0_U + (4 * pin), (PIN_FUNC_GPIO << MCU_SEL_S) | (3u << FUN_DRV_S));
            REG_WRITE(GPIO_FUNC0_OUT_SEL_CFG_REG + (4 * pin), s_lane1_signals[i] | GPIO_FUNC0_OEN_SEL);
            REG_WRITE(GPIO_ENABLE_W1TS_REG, 1u << pin);
        } else {
            REG_WRITE(PERIPHS_IO_MUX_GPIO0_U + (4 * pin), (PIN_FUNC_GPIO << MCU_SEL_S) | (3u << FUN_DRV_S));
            REG_WRITE(GPIO_FUNC0_OUT_SEL_CFG_REG + (4 * pin), s_lane1_signals[i] | GPIO_FUNC0_OEN_SEL);
            REG_WRITE(GPIO_ENABLE1_W1TS_REG, 1u << (pin - 32));
        }
    }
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

    /* 1. Initialize dedicated GPIO routing */
    setup_dedicated_gpios();
    printf("[WiFiSDR] Dedicated GPIOs initialized\n");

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
