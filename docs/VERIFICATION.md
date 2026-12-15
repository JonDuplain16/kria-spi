# What was verified, and what was not

No KR260 was connected while this port was made. Everything below was checked with Vivado
2024.2, xsim and a PC. The last section lists what only a board can confirm.

## Verified

| what | how | result |
|---|---|---|
| SPI core, all modes / dividers / bit orders, slave timing windows | `build.bat sim` (`tb_spi`) | pass |
| Stripe DMA + SPI cores, 3 / 4 / 8 lanes, AXI protocol, backpressure | `build.bat sim` (`tb_system`) | pass |
| **Lockstep**: SCLK and CS pins identical on all lanes in every clock cycle, in all modes, with stalls, masks, framing; no deadlock with unequal settings | `tb_system`, pin-level checker | 0 misaligned cycles in every lockstep case |
| The generated block design: address map as in `platform_map.h`, PS-to-PL AXI-Lite path, DMA-to-DDR path (64-bit HP0, low 2 GB), interrupt, reset values, each GPIO bit on its own pin, lockstep at the top-level pins | `build.bat simbd` (`tb_bd`, PS = AMD's Zynq MPSoC verification IP) | pass |
| Implementation for xck26-sfvc784-2LV-c with the KR260 board preset: timing, one clock, no unconstrained paths, I/O flip-flops, pin skew inside and between domains, DRC, methodology, every port on a package pin | `build.bat hw` -> `SIGNOFF.txt` | all pass, setup slack 3.19 ns, skew over all SPI outputs 0.049 ns |
| Pin assignment | `reports/io.rpt` compared with the pin table (README) | matches |
| Firmware logic: protocol, reassembly, all commands, SPI driver against the register map, lockstep control, GPIO, statistics | `build.bat fwsim`: the real `sw/app/src` compiled for the PC, driven by the real host test suite (`zlink.py test`, `soak`) over UDP, against a register-level model of the FPGA | 76/76 checks (incl. send-and-forget: no reply datagrams, refusals counted, confirmations on request), 3 and 4 lanes, soak without errors |
| Firmware builds for the target: AArch64 EL3 app, lwIP BSP, FSBL, PMU firmware from the XSA; BOOT.BIN | `build.bat sw boot` | builds without warnings from the application sources; BOOT.BIN 3.3 MB (slot limit about 13 MB); partitions checked with `bootgen -read` |
| PS configuration | generated `psu_init.c` | no PS-GTR/SERDES init (unused transceiver peripherals disabled), RGMII strap pins MIO45/47/49 without pulls as in AMD's Linux device tree, GEM1 on MIO38-51, UART1 on MIO36/37, I2C1 on MIO24/25 |

## Taken from documentation, not testable here
The research sources are AMD's board files (shipped with Vivado), the K26 data sheet DS987,
the KR260 user guide UG1092, AMD's Linux device tree for the KR260, AMD's Kria bare-metal
guide, and the embeddedsw sources shipped with Vitis.

* **Header pinout.** FPGA package pin <-> SOM connector pin comes from AMD's board files and
  DS987 (cross-checked, all 28 pins). SOM connector pin <-> J21 header pin comes from one
  community transcription of the carrier schematic; it is consistent with the systematic
  naming (GPIOn = HDCn) and with the pins quoted in other projects, but I could not open AMD's
  schematic (login required). **Check with a meter or scope before wiring something that
  cannot tolerate a wrong pin**: `python host\zlink.py` GPIO commands, or a transfer on one
  lane with a `lane_mask`, make each pin easy to identify.
* **Ethernet PHY reset.** `board.c` uses the exact I2C sequence of AMD's own Kria recovery
  application for the KR260 (reset controller at 0x11, register 0xDB, GEM1 PHY released). The
  PHY itself (TI DP83867, address 8) is handled by the stock lwIP driver, with the same RGMII
  delay values as AMD's Linux device tree.
* **JTAG loading.** `tools/jtag_run.tcl` follows AMD's documented Kria bare-metal sequence.
* **PL and header power.** DS987/UG1092: the SOM sequences the PL rails and the carrier's
  3.3 V I/O rails by itself; nothing in firmware is required.
* **Fan.** `fan_en_b` is driven low (fan on), inferred from the signal name and AMD's inverted
  PWM setting. If the fan does not spin, bit 2 of GPIO port 0 inverts it.
* **User LEDs.** Pins F8/E8 are from the board file; active-high is assumed. If the heartbeat
  LED looks inverted, that is all it is.

## Only a board can confirm (first power-up checklist)
1. `build.bat run-prebuilt` reaches `ready` on the UART (JTAG flow, PMU firmware, FSBL, DDR).
2. The UART shows the PHY at address 8 with `link speed ... 1000`, and `zlink.py ping` answers
   (PHY reset release, RGMII timing, jack J10C).
3. `zlink.py test --no-pads` passes: on the board this adds the real Ethernet path, the real
   DDR/cache behaviour, the 25 MHz rate measurement and the FPGA lockstep monitor to what the
   simulations covered.
4. A scope on two SCLK pins shows them edge-aligned (lockstep), and the pins are where the
   table says.
5. Fan spins, heartbeat LED blinks.
6. Optional: BOOT.BIN in a QSPI A/B slot through the Image Recovery tool.

Not covered at all without hardware: signal integrity on your wiring at 25 MHz, your slaves'
clock-to-out against the MISO sampling point (`docs/TIMING.md`), and long soak runs over real
Ethernet (the Zybo build needed two fixes there; both are carried over).
