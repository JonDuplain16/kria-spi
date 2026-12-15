/* board.h -- KR260 carrier specifics */
#ifndef BOARD_H
#define BOARD_H
/* Release the reset of the GEM1 Ethernet PHY (RJ45 J10C). Must run before lwIP probes the
 * PHY. Returns 0, or a negative step number if the I2C reset controller did not answer. */
int board_eth_phy_release(void);
#endif
