#include <stdint.h>
#include <stdbool.h>

#include "soc/gpio_reg.h"
#include "soc/gpio_sig_map.h"
#include "soc/io_mux_reg.h"
#include "soc/i2s_reg.h"
#include "soc/system_reg.h"

#define REG_WRITE(addr, val)   (*(volatile uint32_t *)(addr) = (uint32_t)(val))
#define REG_READ(addr)        (*(volatile uint32_t *)(addr))
#define REG_SET_BIT(addr, bit) (*(volatile uint32_t *)(addr) |= (uint32_t)(bit))
#define REG_CLR_BIT(addr, bit) (*(volatile uint32_t *)(addr) &= ~(uint32_t)(bit))

/*
 * Initialize continuous 20.000 MHz forwarded master clock on GPIO 41.
 *
 * Source: BBPLL 240 MHz divided by 12 using hardware I2S0 MCLK generator.
 * Runs completely autonomously in hardware with zero CPU intervention.
 */
void clock_out_init(void)
{
    /* Enable I2S0 bus clock and release reset */
    REG_SET_BIT(SYSTEM_PERIP_CLK_EN0_REG, SYSTEM_I2S0_CLK_EN);
    REG_CLR_BIT(SYSTEM_PERIP_RST_EN0_REG, SYSTEM_I2S0_RST);

    /* Disable Tx clock temporarily for configuration */
    REG_CLR_BIT(I2S_TX_CLK_CONF_REG(0), I2S_TX_CLK_EN);

    /*
     * Select PLL_240M as clock source:
     *   TX_CLK_SEL: 2 = PLL_240M
     *   TX_CLKM_DIV_NUM = 12 (240 MHz / 12 = 20.000 MHz)
     *   TX_CLKM_DIV_X   = 0
     *   TX_CLKM_DIV_Y   = 0
     *   TX_CLKM_DIV_Z   = 0
     *   TX_CLK_ACTIVE   = 1
     */
    uint32_t clk_conf = (2u << I2S_TX_CLK_SEL_S) |
                        (12u << I2S_TX_CLKM_DIV_NUM_S) |
                        I2S_TX_CLK_ACTIVE;
    REG_WRITE(I2S_TX_CLK_CONF_REG(0), clk_conf);

    /* Enable Tx clock generator */
    REG_SET_BIT(I2S_TX_CLK_CONF_REG(0), I2S_TX_CLK_EN);

    /*
     * Route I2S0 MCLK to GPIO 41 via GPIO Matrix:
     *   GPIO 41 is in register range > 31 (uses GPIO_OUT1 / FUNC41)
     */
    /* Set IO MUX function to GPIO */
    REG_WRITE(PERIPHS_IO_MUX_GPIO0_U + (4 * 41), (PIN_FUNC_GPIO << MCU_SEL_S) | (1u << FUN_DRV_S));

    /* Route I2S0_MCLK_OUT_IDX to GPIO 41 */
    REG_WRITE(GPIO_FUNC0_OUT_SEL_CFG_REG + (4 * 41), I2S0_MCLK_OUT_IDX | GPIO_FUNC0_OEN_SEL);

    /* Enable output buffer for GPIO 41 (Bit 9 of GPIO_ENABLE1 = 41 - 32) */
    REG_WRITE(GPIO_ENABLE1_W1TS_REG, (1u << (41 - 32)));

    __asm__ __volatile__("memw" ::: "memory");
}
