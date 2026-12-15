# Changing the design and rebuilding (Windows)

Everything is one command: `build.bat <steps>` in a Command Prompt opened in the project
folder (in PowerShell type `.\build.bat`). Steps can be chained; the chain stops at the first
failure. Which steps you need depends on what you changed:

| I changed ... | run | time |
|---|---|---|
| C code in `sw\app\src` (your commands, IP address, SPI defaults) | `build.bat app run` | seconds |
| the block design in the **Vivado GUI** | `build.bat impl sw boot run` | ~25 min |
| Verilog of the two custom IPs in `ip_repo\` | `build.bat ip hw sw boot run` | ~30 min |
| settings in `hw\scripts\build_hw.tcl` (number of SPI domains, pins) | `build.bat hw sw boot run` | ~30 min |
| nothing, fresh checkout | `build.bat all run` | ~30 min |

`run` loads the result into the board over JTAG (nothing is written to flash). Leave it out
if no board is connected; the files are in `build\out\` either way.

---

## A. Change the firmware (C code)

1. Edit files in `sw\app\src\` with any editor. `app_main.c` is the place for your own
   commands, `app_config.h` for IP address / MAC / port / SPI defaults.
2. `build.bat app run`
   * `app` compiles (`build\out\app.elf`), `run` loads bitstream + firmware over JTAG.
   * The UART (115200 baud) prints `ready` when it is up.
3. For a board that boots by itself, also make the boot image: `build.bat app boot`
   -> `build\out\BOOT.BIN`, then QUICKSTART.md section 5.

Compile errors appear directly in the window. You never need to rebuild the FPGA or the
BSP for a C change.

Without a board: `build.bat fwsim` runs your firmware on the PC against a model of the FPGA
and runs the host test suite against it (needs Git Bash).

---

## B. Change the FPGA design in the Vivado GUI

### 1. Open the project
```
build.bat gui
```
(If it says the project does not exist, run `build.bat hw` once; that creates
`build\hw\kria_net_spi.xpr`.) In Vivado: **Flow Navigator -> IP INTEGRATOR -> Open Block
Design**.

### 2. Make your change
Typical changes:

* **Add an AXI peripheral** (your own register block, another AXI GPIO, a timer, ...):
  1. Right-click the canvas -> **Add IP**, pick the block.
  2. Double-click `axi_periph`, raise **Number of Master Interfaces** by one.
  3. Connect the new `Mxx_AXI` of `axi_periph` to the block's `S_AXI`.
  4. Connect the clock: `ps/pl_clk0` to `axi_periph/Mxx_ACLK` and to the block's clock pin.
  5. Connect the reset: `rst_100/peripheral_aresetn` to `axi_periph/Mxx_ARESETN` and to the
     block's reset pin. (Vivado's green **Run Connection Automation** banner does steps 2-5
     for most IP: tick the new block and accept the defaults, with clock `pl_clk0`.)
  6. **Address Editor** tab: give the block a free address in `0xA000_0000 - 0xAFFF_FFFF`
     (used so far: `0xA000_0000 - 0xA007_FFFF`). Do not move the existing blocks: the firmware
     expects them where `sw\app\src\platform_map.h` says.
* **Change a parameter of an existing block**: double-click it (for example an SPI domain's
  default SCLK divider, or the DMA's FIFO depth).
* **Put your own logic between the DMA and an SPI domain**: delete the `m0X_axis` / `s0X_axis`
  connection and insert a block with AXI-Stream byte interfaces. Keep the same number of
  bytes per transfer on every lane, or switch lockstep off.
* **New pins**: right-click a pin of your block -> **Make External**, then put the pin
  location in a file `hw\constraints\<anything>.xdc` (create the folder), for example
  ```
  set_property -dict {PACKAGE_PIN H12 IOSTANDARD LVCMOS33} [get_ports my_signal]
  ```
  and add that file to the project (**Add Sources -> Add or create constraints**, untick
  "copy into project"). Files in `hw\constraints\` are also picked up automatically by
  scripted builds. Do not edit `build\hw\constraints.xdc`: it is generated. A pin that is
  already used by a Pmod or header GPIO must first be freed there (remove the GPIO block or
  shrink its width).

Keep everything on the one clock (`pl_clk0`, 100 MHz) unless you know why you need another.

### 3. Check and save
Press **F6** (Validate Design). Fix anything it reports, then **Ctrl+S**. Close Vivado (the
build needs the project).

### 4. Build
```
build.bat impl sw boot
```
* `impl` builds the project **as you left it**: validates the block design, synthesizes,
  implements, writes the bitstream, runs the sign-off and exports `system.xsa`. It prints
  the sign-off table; the log is `build\impl_build.log`.
* `sw` regenerates the PMU firmware, FSBL and BSP from the new `system.xsa` and recompiles
  the application. `boot` makes `BOOT.BIN`.
* Add `run` at the end to load it into the board.

`impl` also saves your block design as `hw\bd\system_bd.tcl`. From then on `build.bat hw`
and `build.bat all` (which always start from an empty project) rebuild **your** design, so
it survives deleting `build\` and can be committed to git. To go back to the original design,
delete `hw\bd\system_bd.tcl` and run `build.bat hw`.

> `build.bat hw` throws the Vivado project away and builds a new one. If you edited the
> block design in the GUI, always build with `build.bat impl`. (As a safety net, `hw` copies
> the block design it is about to replace to `build\bd_backup\`.)

### 5. Use the new hardware from the firmware
* The address of your block: Vivado's Address Editor, or after `build.bat sw` in
  `build\sw\bsp\psu_cortexa53_0\include\xparameters.h`.
* Access it with `Xil_In32(addr)` / `Xil_Out32(addr, value)` (`#include "xil_io.h"`) from
  `app_main.c`. Add a line to `platform_map.h` for the address.
* To reach it from the host with `z.reg_read()` / `z.reg_write()`, add its window to
  `reg_windows[]` in `sw\app\src\commands.c`. Addresses outside the listed windows are
  refused, because reading an address nothing answers at stops the CPU.
* Then `build.bat app run`.

### If the sign-off fails after your change
`build\hw\SIGNOFF.txt` lists every check. A **timing** failure (WNS/WHS negative) is real:
look at `build\hw\reports\timing_summary.rpt`. The other checks describe the base design
(exactly one clock, SPI pin skew, every port has a pin, ...). If your change breaks one of
them on purpose (for example a second clock), build with
```
set HW_SIGNOFF_WARN=1
build.bat impl sw boot
```
and they are reported without stopping the build. Timing always stops it.

---

## C. Change the Verilog of the custom IPs

The SPI domain and the DMA are plain Verilog in `ip_repo\axis_spi_master\hdl\` and
`ip_repo\axi_stripe_dma\hdl\`.

1. Edit the Verilog.
2. `build.bat sim` (RTL regression, a few minutes, no board) until it passes.
3. `build.bat ip hw sw boot run` (`ip` repackages the IP, `hw` rebuilds from scratch with it).

If you also have GUI changes: they are in `hw\bd\system_bd.tcl` (written by your last
`build.bat impl`), and `hw` rebuilds from that file, so both are kept.

---

## What each step does and where things end up

| step | does | output |
|---|---|---|
| `hw` | fresh Vivado project from scripts, implementation, sign-off | `build\hw\` (project `kria_net_spi.xpr`, `SIGNOFF.txt`, `reports\`), `build\out\system.bit`, `system.xsa` |
| `impl` | same, but for the existing project as edited in the GUI | same, plus `hw\bd\system_bd.tcl` |
| `gui` | opens the project in Vivado | |
| `ip` | repackages the IPs in `ip_repo\` | `ip_repo\*\component.xml` |
| `sw` | PMU firmware + FSBL + BSP from `system.xsa`, then `app` | `build\sw\`, `build\out\pmufw.elf`, `fsbl.elf` |
| `app` | compiles `sw\app\src` | `build\out\app.elf` |
| `boot` | bootgen | `build\out\BOOT.BIN` |
| `run` | JTAG: bitstream, PMU firmware, FSBL, app | board running; `build\jtag.log` |
| `run-prebuilt` | same with the shipped binaries in `prebuilt\` | |
| `sim`, `simbd`, `fwsim` | RTL regression, block-design simulation, firmware on the PC | PASS / FAIL in the window |
| `flash` | prints how to install `BOOT.BIN` in the QSPI A/B slots | |

Logs: `build\hw_build.log`, `build\impl_build.log`, `build\sw\bsp_*.log`, `build\jtag.log`.
