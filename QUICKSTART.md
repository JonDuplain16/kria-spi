# Quick start on Windows: install, build, load, talk to the board

Everything here is for a Windows PC. The same PC can be the build machine and the host that
sends data, or the host can be another machine (Windows or Linux) on the Ethernet cable.
To change the design afterwards see **docs\CHANGING_THE_DESIGN.md**.

> This build was verified in simulation and by Vivado sign-off, not on a board (none was
> connected). `docs\VERIFICATION.md` lists what was checked and what the first power-up on
> real hardware still has to confirm. Section 4 below is that first power-up.

## 1. Install (once)
| what | why | notes |
|---|---|---|
| **Vitis 2024.2** (the "Vitis" installer option, which includes Vivado) | builds the FPGA and the firmware, loads over JTAG | In the installer keep **Zynq UltraScale+ MPSoC** under Devices ticked, and "Install cable drivers". Default location `C:\Xilinx`. The free Standard edition covers the K26. |
| **Python 3** from python.org | runs the host tool `host\zlink.py` | No packages needed. `py --version` in a Command Prompt must work. |
| Git for Windows (optional) | only for `build.bat fwsim` (firmware test on the PC) and version control | |
| a serial terminal (optional), e.g. PuTTY or Tera Term | to read the board's UART messages | or `py tools\uart.py` after `py -m pip install pyserial` |

No board files to download: the KR260 files ship with Vivado 2024.2.

## 2. Get the project in place
Put the folder at a **short path without spaces**, e.g. `C:\kria-net-spi` (Vivado fails on
Windows paths longer than 260 characters). Open a **Command Prompt** there: in Explorer,
click the address bar of the folder, type `cmd`, press Enter.

All commands below are typed in that window. In PowerShell write `.\build.bat` instead of
`build.bat`. If Vivado is not in `C:\Xilinx` (or `C:\AMD`, `D:\Xilinx`, `D:\AMD`), first type
`set XILINX_ROOT=E:\Tools\Xilinx` (the folder that contains `Vivado\2024.2`).

## 3. Connect the board
1. **Power**: the 12 V supply on the barrel jack. The SD card does not matter.
2. **USB**: micro-USB cable from **J4** to the PC. It carries JTAG and the UART. Windows
   shows four new "USB Serial Port (COMx)" entries under *Ports* in Device Manager (Win+X ->
   Device Manager). The UART is normally the **second** of the four; if nothing shows on
   that one, try the others. If there are no such entries or JTAG is not found, install the
   cable drivers as administrator:
   `C:\Xilinx\Vivado\2024.2\data\xicom\cable_drivers\nt64\install_drivers_wrapper.bat`
3. **Serial terminal** on that COM port: 115200 baud, 8 data bits, no parity, 1 stop bit, no
   flow control. (PuTTY: Connection type *Serial*, Serial line `COM5`, Speed `115200`.)
4. **Ethernet**: a cable from the RJ45 jack **J10C** (PS Ethernet "GEM1"; the jacks are
   labelled on the board) to the PC, directly or through a switch.
5. **PC network address**: the board is **192.168.50.10**, UDP port **5001**. Give the PC's
   wired adapter an address in the same subnet, either
   * Settings -> Network & Internet -> Ethernet -> IP assignment -> Edit -> Manual -> IPv4:
     IP address `192.168.50.1`, subnet mask `255.255.255.0`, gateway empty, or
   * in a Command Prompt **as administrator** (the adapter name is shown by `ipconfig`):
     `netsh interface ipv4 set address name="Ethernet" static 192.168.50.1 255.255.255.0`
     (back to automatic later: `netsh interface ipv4 set address name="Ethernet" dhcp`).

   A laptop without an Ethernet port needs a USB Ethernet adapter. Wi-Fi keeps working
   alongside. On a Linux host instead:
   `sudo nmcli con add type ethernet ifname <nic> con-name kria ipv4.method manual ipv4.addresses 192.168.50.1/24 ipv4.never-default yes`
6. SPI devices go on the Raspberry Pi header J21 (pin table in README.md). **3.3 V only.**

## 4. Load the prebuilt binaries and test (no compiling)
```
build.bat run-prebuilt
```
This takes about 30 seconds. It loads `prebuilt\` over JTAG (boot mode to JTAG, bitstream,
PMU firmware, FSBL, application) and ends with `RUNNING ...app.elf`. Nothing is written to
flash: a power cycle brings back whatever the board booted before. Close the Vivado hardware
manager first if it is open (only one program can use the JTAG cable).

User LED 0 blinks at 1 Hz and the serial terminal shows:
```
== kria-net-spi (KR260) fw 1.0.0 ==
SPI fan-out: 4 lanes, DMA id 53440110, lockstep on
Start PHY autonegotiation ... autonegotiation complete ... link speed for phy address 8: 1000
zl_net: 192.168.50.10:5001 up
ready
```
Now talk to it:
```
ping 192.168.50.10
py host\zlink.py ping
py host\zlink.py test --no-pads    # network, all SPI modes (internal loopback), lockstep, send-and-forget
py host\zlink.py test              # also drives the 12 spare header pins and the Pmod pins as outputs
```
Use `--no-pads` whenever something is wired to the spare header pins or Pmods. The SPI tests
use the internal loopback, but SCLK/MOSI/CS do toggle on the header.

The first time, Windows Defender Firewall may ask whether Python may use the network: allow
it on private networks. If `ping` works but `zlink.py` times out, the firewall is blocking
Python: allow `python.exe` under *Allow an app through Windows Firewall*, and check that the
wired adapter's network is set to *Private*.

## 5. Build everything from source
```
build.bat all          # FPGA (~25 min) + PMU firmware, FSBL, BSP (~5 min) + app + BOOT.BIN
build.bat run          # load the result (build\out) over JTAG, like run-prebuilt
```
What you see: each step prints `==== name ====`; the FPGA step ends with the sign-off table
(every line must say PASS; it is also in `build\hw\SIGNOFF.txt`), and the last line is
`==== done ====`. If a step fails, the chain stops and names the log file to look at.

The results are in `build\out\`:

| file | what |
|---|---|
| `system.bit`, `system.xsa` | FPGA bitstream and hardware description |
| `pmufw.elf`, `fsbl.elf` | PMU firmware and first-stage boot loader, generated from `system.xsa` |
| `app.elf` | the firmware |
| `BOOT.BIN` | all of them in one boot image for the QSPI flash (section 6) |

After that, a firmware change is `build.bat app run` (seconds), and a change made in the
Vivado GUI is `build.bat impl sw boot run`. **docs\CHANGING_THE_DESIGN.md** walks through
both, step by step.

Checks that need no board:
```
build.bat sim          # RTL regression: SPI core, DMA + SPI system incl. lockstep (xsim)
build.bat simbd        # the whole block design in xsim (after build.bat hw)
build.bat fwsim        # the real firmware sources on this PC against a model of the FPGA (needs Git Bash)
```

## 6. Boot from flash (optional)
The KR260 always boots from the SOM's QSPI flash through AMD's A/B image selector. Do not
write BOOT.BIN to flash offset 0. Use the board's built-in **Image Recovery** tool:
1. Hold **FWUEN**, press and release **RESET** (or power on), release FWUEN.
2. Connect the PC to jack **J10C**, give it a static address 192.168.0.x, browse to
   `http://192.168.0.111`.
3. Upload `build\out\BOOT.BIN` (or `prebuilt\BOOT.BIN`) to image **A** or **B**, mark that image
   bootable and select it as the requested boot image, then reset.

Keep the factory boot firmware in the other slot so Linux still boots when you select it
again. Do not install this BOOT.BIN with `xmutil bootfw_update` from Linux: that expects the
new image to confirm itself from Linux on its first boot, which a bare-metal image cannot do.

## 7. Several boards on one network
Every board runs the same firmware, so give each its own **IP and MAC** in
`sw\app\src\app_config.h` (`APP_IP_ADDR`, `APP_MAC_ADDR`), then `build.bat app boot`.

## Troubleshooting
| symptom | fix |
|---|---|
| `'build.bat' is not recognized` | run it as `.\build.bat`, from the folder that contains it |
| `Vivado 2024.2 not found` | `set XILINX_ROOT=D:\Xilinx` (the folder containing `Vivado\2024.2`) |
| `JTAG target ... not found` | USB cable on J4 / drivers (section 3), board powered, close other Vivado hardware managers. After a failed JTAG run, power-cycle the board before the next try |
| UART shows `Ethernet PHY reset controller ... not responding` | I2C to the carrier failed: reseat the SOM, power-cycle |
| UART shows `Auto negotiation error` / ping fails | cable in **J10C** (not the other three jacks), PC address 192.168.50.1 on the wired adapter (section 3). The link also comes up if the cable is plugged in later |
| user LED 1 on alone | network init failed (see the UART) |
| `xsct ... failed` in `sw` | rerun `build.bat sw`; logs in `build\sw\bsp_*.log` |
| UART text | any serial terminal at 115200 8N1, or `python tools\uart.py 30 COMx` (needs pyserial) |
