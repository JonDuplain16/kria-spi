/*
 * board.c -- KR260 carrier bring-up that psu_init / the FSBL do not do.
 *
 * The resets of the two PS Ethernet PHYs (and the USB PHYs/hubs) are not on MIO pins: they
 * are outputs of a small I2C reset controller (SLG7XL45106, address 0x11 on PS I2C1,
 * MIO24/25). Output register 0xDB: bit 6 = PS_GEM1_RESET_B, bit 5 = PS_GEM0_RESET_B,
 * bits 0-4 = USB / SD resets (active low). The sequence below is the one AMD's Kria image
 * recovery application uses for the KR260 (embeddedsw lib/sw_apps/img_rcvry, xbir_i2c.c):
 * all resets asserted, 200 us, then only the GEM1 PHY released, then 250 ms for the PHY.
 *
 * Only GEM1's PHY (DP83867, MDIO address 8, RGMII, J10C) is released. The GEM0 PHY shares
 * the same MDIO bus (address 4): kept in reset it stays invisible, so the lwIP adapter
 * finds exactly one PHY.
 */
#include "xparameters.h"
#include "xiicps.h"
#include "xil_printf.h"
#include "sleep.h"
#include "board.h"

#define RESET_CTRL_I2C_ADDR  0x11u
#define RESET_CTRL_REG       0xDBu
#define GEM1_RESET_RELEASED  0x40u
#define I2C_SCLK_HZ          100000u

static XIicPs iic;

static int bus_idle(void)
{
    for (u32 n = 0; n < 1000000u; n++)
        if (!XIicPs_BusIsBusy(&iic)) return 0;
    return -1;
}

static int reg_write(u8 value)
{
    u8 buf[2] = { RESET_CTRL_REG, value };
    if (XIicPs_MasterSendPolled(&iic, buf, sizeof(buf), RESET_CTRL_I2C_ADDR) != XST_SUCCESS) return -1;
    return bus_idle();
}

int board_eth_phy_release(void)
{
    XIicPs_Config *cfg = XIicPs_LookupConfig(XPAR_XIICPS_0_DEVICE_ID);    /* I2C1: the only one enabled */
    if (!cfg) return -1;
    if (XIicPs_CfgInitialize(&iic, cfg, cfg->BaseAddress) != XST_SUCCESS) return -2;
    if (XIicPs_SetSClk(&iic, I2C_SCLK_HZ) != XST_SUCCESS) return -3;
    if (bus_idle()) return -4;
    int r = -5;
    for (int attempt = 0; attempt < 3 && r; attempt++) {
        r = 0;
        if (reg_write(0x00)) { r = -5; continue; }
        usleep(200);
        if (reg_write(GEM1_RESET_RELEASED)) { r = -6; continue; }
    }
    usleep(250000);
    return r;
}
