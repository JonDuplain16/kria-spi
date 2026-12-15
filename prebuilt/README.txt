Built binaries of kria-net-spi for the KR260 (Vivado/Vitis 2024.2).
Verified by simulation and Vivado sign-off only; not yet run on a board (docs/VERIFICATION.md).
  system.bit / system.xsa   FPGA (4 SPI domains on the Raspberry Pi header, lockstep)
  pmufw.elf, fsbl.elf       PMU firmware and FSBL generated from system.xsa
  app.elf                   firmware (192.168.50.10, UDP 5001, Ethernet jack J10C)
  BOOT.BIN                  all of the above, for a QSPI A/B slot (QUICKSTART.md, section 5)
  SIGNOFF.txt               timing / skew sign-off of system.bit;  constraints.xdc: its pin map
Run over JTAG:  build.bat run-prebuilt
(The ELF files here are debug-stripped; build\out\ holds the full ones after a build.)
