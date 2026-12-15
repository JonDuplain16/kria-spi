# Timing and stability

## One clock domain
The whole PL runs on `clk_pl_0` = 100 MHz (PS `pl_clk0`). AXI HPM0, AXI HP0, the stripe DMA,
every SPI domain and the AXI GPIOs share it, so the design has **no clock-domain crossings**
of its own (sign-off checks that exactly one clock exists). SCLK is not a clock in the FPGA.
It is a data output toggled by a counter, so `f_SCLK = 100 MHz / (2 x SCLK_DIV)`: 25 MHz at
the default `SCLK_DIV = 2`. (The PS derives 100 MHz from its 33.33 MHz reference; the BSP
reports 99.999 MHz, i.e. 10 ppm below nominal.)

## SPI pins
* SCLK, MOSI and CS leave through **I/O flip-flops** (`HDIOLOGIC`), all 12 outputs in the
  same bank (44). Sign-off checks the placement, the clock-to-pad delay and the skew.
  Measured in the shipped build (`prebuilt/SIGNOFF.txt`):

| quantity | value |
|---|---|
| clock-to-pad, all SPI outputs | 3.45 ns (fast corner) to 6.81 ns (slow corner) |
| skew SCLK / MOSI / CS inside a domain | <= 0.044 ns |
| skew over all outputs of all 4 domains | 0.049 ns |
| SCLK to SCLK between domains | 0.029 ns |
| setup slack of the PL at 100 MHz | 3.19 ns |

* Every SPI event sits on a whole 10 ns cycle and all pins are skew-matched, so the slave
  sees these margins (default 25 MHz, mode 0):

| quantity                         | value                                   |
|----------------------------------|-----------------------------------------|
| MOSI setup before sampling edge  | 1 SCLK half period = 20 ns              |
| MOSI hold after sampling edge    | 20 ns                                   |
| CS active to first SCLK edge     | (CS_SETUP + 1 + SCLK_DIV) cycles >= 50 ns |
| last SCLK edge to CS release     | max(CS_HOLD, MISO_DELAY) + 1 cycles      |
| CS inactive between frames       | >= CS_IDLE + 2 cycles                     |

* **MISO** enters through an I/O flip-flop plus one more flip-flop (metastability
  resolution), and is sampled `MISO_DELAY` cycles after each internal sample edge. The default
  `MISO_DELAY = SCLK_DIV + 2` samples the pin at the moment the FPGA launches the next
  opposite SCLK edge, the latest safe point. The slave's data-valid window at the pin is about
  `[prev shift edge + t_pad + tCO_max, next shift edge + t_pad + tCO_min]` with t_pad = 3.5 to
  6.8 ns, so at 25 MHz this sample point tolerates a slave clock-to-out up to about **30 ns**
  and has at least 3.4 ns of hold margin even with tCO = 0. For a very fast slave on long
  wires, `MISO_DELAY` can be moved by 1 cycle either way at runtime (`spi_cfg(miso_delay=...)`).
  Because MISO's phase depends on the external device, it is a declared false path, and the
  sampling window above is the timing budget.
* `SLEW SLOW, DRIVE 8` (LVCMOS33) on the outputs keeps ringing down on jumper wires; 25 MHz
  needs nowhere near FAST slew. MISO has a pull-up, so an unconnected lane reads `0xFF`.
  The header pins go straight to the FPGA (no series resistors or level shifters): 3.3 V only.

## Lockstep (aligned clocks between domains)
`axis_spi_master` loads a byte only at a decision point (idle, a byte boundary, or parked
inside a frame) and only when `sync_go` is high. `axi_stripe_dma` drives `sync_go` = AND of the
`sync_rdy` outputs of the lanes in the transfer's mask (when CTRL.SYNC is set). So every lane
loads every byte in the same clock cycle, and the state machines, which are identical and get
the same settings, stay in the same state: SCLK and CS are equal on all lanes in every cycle,
not just equal in frequency. When a lane must wait (its DDR data or readback FIFO is late), no
lane starts the next byte: SCLK parks at its idle level with CS held, on all lanes together.

At the pins the lanes differ only by the I/O skew above (0.05 ns), far below anything an SPI
slave can resolve, so a single SCLK pin can clock all slaves, with the other domains
supplying only MOSI/MISO (and CS, or one shared CS).

The DMA's SYNC_ERR register counts the cycles in which the (pre-pin) SCLK or CS of the
active lanes differed during lockstep transfers. It is the on-board proof of alignment: 0
after any number of transfers with equal lane settings.

Lockstep costs no throughput: all lanes are fed from DDR faster than they shift out.

## Verified in simulation (hw/sim; `build.bat sim`, `build.bat simbd`)
* `tb_spi`: all 4 modes x MSB/LSB x SCLK_DIV 1/2/5, slave tCO from 1 ns (hold side) up to 75 %
  of the SCLK period (setup side). The slave model drives X outside its valid window, so a
  sample at the wrong time fails. CS framing per TLAST and per N bytes, gaps in the TX stream,
  RX backpressure, loopback, and gap-free streaming (SCLK never pauses when data is available).
* `tb_system` (3, 4 and 8 lanes): the DMA plus real SPI cores plus slave models plus an AXI memory
  with random backpressure (down to 15 % ready) and protocol checks (burst length <= 16, no
  4 KB crossing, WLAST). Odd lengths, unaligned-to-4K bases, strides, masks, read-only/fill and
  TX-only transfers, zero length, and START-while-busy, with every lane in a different SPI mode
  and lockstep off. Then lockstep: all modes and dividers, starved memory (lanes stall and
  resume together), tiny / zero / large transfers, masked lanes, CS framing every 3 bytes, a
  lane still in its inter-frame gap when the next transfer starts. A checker compares the
  SCLK and CS **pins** of all active lanes in every clock cycle: 0 differing cycles in every
  lockstep case. The same transfer without lockstep shows thousands of differing cycles (the
  checker is not blind), a lane with different CPOL is flagged by SYNC_ERR, and lanes with
  different dividers neither deadlock nor corrupt data.
* `tb_bd`: the generated block design with AMD's Zynq MPSoC verification IP as the PS:
  address map, interrupt, DDR path through S_AXI_HP0_FPD, every GPIO bit to its pin, and
  lockstep at the top-level pins at 25 and 50 MHz.
