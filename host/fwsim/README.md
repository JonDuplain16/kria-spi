# fwsim: the firmware on a PC

`run.sh` (or `build.bat fwsim`) compiles the real firmware sources in `sw/app/src` (all but
`board.c`) for Windows with a host gcc (the MinGW gcc that ships inside Vivado is found
automatically; `HOST_GCC` overrides), starts it, and runs `host/zlink.py test` and `soak`
against it over localhost UDP, for 4 and 3 lanes. Needs Git Bash and Python 3.

* `shim/` replaces the Xilinx BSP and lwIP headers. `fwsim.c` implements them: a real UDP socket,
  malloc'ed pbufs, the performance counter as the timer.
* `pl_model.c` models the FPGA at register level (stripe DMA with lockstep and its
  misalignment counter, SPI lanes with loopback and pulled-up MISO, GPIO). A transfer runs on
  the firmware's own buffers and reports DONE after the time the hardware would need. Any
  access outside the block design's address map, or an SPI reconfiguration during a
  transfer, aborts the run.
* The executable is linked at a low address without ASLR, so buffers sit below 4 GB as on the
  target (the DMA registers are 32 bit).

It does not cover: the Ethernet MAC/PHY drivers, interrupts, caches, real timing. Running it
by hand: `build/fwsim/fwsim.exe`, then `python host/zlink.py --ip 127.0.0.1 ping`.
