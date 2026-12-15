`timescale 1ns / 1ps
// Block-design level test: the real system_wrapper (PS replaced by AMD's Zynq MPSoC
// verification IP, everything else the generated RTL: interconnects, stripe DMA, SPI domains,
// AXI GPIOs) with SPI slave models on the pins. It does what the firmware does, through the
// same bus paths:
//   - reads/writes every peripheral at the addresses in sw/app/src/platform_map.h
//     (M_AXI_HPM0_FPD -> axi_periph -> AXI-Lite)
//   - puts data in DDR, runs striped transfers with readback (stripe_dma -> axi_hp ->
//     S_AXI_HP0_FPD -> DDR), waits for the PL->PS interrupt
//   - checks the data seen by each SPI slave, the readback in DDR, that the SPI pins of all
//     domains are cycle-identical (lockstep), and that every GPIO bit reaches its pin.
// Run with: build.bat simbd. Prints "TB_BD PASS" or "TB_BD FAIL".
module tb_bd;
    localparam int NCH = 4;
    localparam int HDRW = 12;
    // sw/app/src/platform_map.h
    localparam logic [39:0] DMA = 40'hA000_0000, SPI0 = 40'hA001_0000, GPIO_BOARD = 40'hA002_0000,
                            GPIO_HDR = 40'hA003_0000, GPIO_PMOD0 = 40'hA004_0000;

    wire [NCH-1:0] sclk, mosi, cs, miso;
    wire [2:0] board_out;
    wire [HDRW-1:0] hdr;
    wire [7:0] pmod1, pmod2, pmod3, pmod4;

    system_wrapper dut (
        .spi0_sclk(sclk[0]), .spi0_mosi(mosi[0]), .spi0_cs(cs[0]), .spi0_miso(miso[0]),
        .spi1_sclk(sclk[1]), .spi1_mosi(mosi[1]), .spi1_cs(cs[1]), .spi1_miso(miso[1]),
        .spi2_sclk(sclk[2]), .spi2_mosi(mosi[2]), .spi2_cs(cs[2]), .spi2_miso(miso[2]),
        .spi3_sclk(sclk[3]), .spi3_mosi(mosi[3]), .spi3_cs(cs[3]), .spi3_miso(miso[3]),
        .board_out_tri_o(board_out), .hdr_tri_io(hdr),
        .pmod1_tri_io(pmod1), .pmod2_tri_io(pmod2), .pmod3_tri_io(pmod3), .pmod4_tri_io(pmod4));

    `define PS dut.system_i.ps.inst
    wire clk = dut.system_i.ps.pl_clk0;

    // slaves: each lane a different response pattern (ID), all the same SPI mode
    bit      cfg_cpol, cfg_cpha;
    realtime cfg_tco = 12ns;
    event    ev_cfg, ev_reset, ev_snap;
    logic [7:0] snap_rx[NCH][$];
    int      snap_frames[NCH], snap_err[NCH];
    genvar g;
    generate for (g = 0; g < NCH; g++) begin : ch
        spi_slave_model #(.ID(g)) slv (.sclk(sclk[g]), .mosi(mosi[g]), .cs(cs[g]), .miso(miso[g]));
        always @(ev_cfg) begin slv.cpol = cfg_cpol; slv.cpha = cfg_cpha; slv.lsb = 0; slv.csah = 0; slv.tco = cfg_tco; end
        always @(ev_reset) slv.reset_model();
        always @(ev_snap) begin
            snap_rx[g] = slv.rx_bytes; snap_frames[g] = slv.frame_ends.size(); snap_err[g] = slv.errors;
        end
    end endgenerate
    function automatic logic [7:0] slv_resp(int c, int i);
        longint li = i;
        return byte'((li * 29 + 8'h5A + c * 17) ^ (li >> 8));
    endfunction

    int errors = 0;
    // lockstep checker on the pins
    logic [NCH-1:0] chk_mask = '0;
    int pin_mis = 0, pin_edges = 0;
    logic sclk_q = 0;
    always @(negedge clk) begin
        logic [NCH-1:0] s, c;
        s = sclk & chk_mask; c = cs & chk_mask;
        if ((s != 0 && s != chk_mask) || (c != 0 && c != chk_mask) || $isunknown(s) || $isunknown(c)) pin_mis++;
        if (chk_mask != 0 && (|s) != sclk_q) pin_edges++;
        sclk_q = |s;
    end

    task automatic wr(input logic [39:0] a, input logic [31:0] d);
        logic [1:0] resp;
        `PS.write_data(a, 4, d, resp);
        if (resp !== 2'b00) begin $display("FAIL write 0x%010x: response %0d", a, resp); errors++; end
    endtask
    task automatic rd(input logic [39:0] a, output logic [31:0] d);
        logic [1:0] resp;
        logic [2047:0] w;
        `PS.read_data(a, 4, w, resp);
        d = w[31:0];
        if (resp !== 2'b00) begin $display("FAIL read 0x%010x: response %0d", a, resp); errors++; end
    endtask
    task automatic expect_reg(string name, input logic [39:0] a, input logic [31:0] want);
        logic [31:0] v;
        rd(a, v);
        if (v !== want) begin $display("FAIL %s @0x%010x = %08x, expected %08x", name, a, v, want); errors++; end
        else $display("ok   %s @0x%010x = %08x", name, a, v);
    endtask
    // DDR model access in whole 64-bit words (addresses 8-byte aligned)
    logic [7:0] shadow [logic [39:0]];      // what the TB put in DDR
    task automatic mem_wr8(input logic [39:0] a, input logic [7:0] d);
        logic [39:0] wa = {a[39:3], 3'b000};
        logic [63:0] w;
        shadow[a] = d;
        for (int k = 0; k < 8; k++) w[k*8 +: 8] = shadow.exists(wa + k) ? shadow[wa + k] : 8'h00;
        `PS.write_mem(w, wa, 8);
    endtask
    // What ends up in DDR = what the TB loaded, overlaid with every write beat the design
    // delivers at the PS S_AXI_HP0_FPD port (monitored on the port itself: AW/W handshakes,
    // strobes honoured, OKAY response required). The PS model's own DDR array is not used for
    // the readback check: it commits the last write burst lazily.
    typedef struct { logic [48:0] addr; int len; } aw_t;
    aw_t awq[$];
    int wbeat = 0, hp_wr_beats = 0, hp_bad_resp = 0;
    always @(posedge clk) begin
        if (dut.system_i.ps.saxigp2_awvalid && dut.system_i.ps.saxigp2_awready)
            awq.push_back('{dut.system_i.ps.saxigp2_awaddr, dut.system_i.ps.saxigp2_awlen + 1});
        if (dut.system_i.ps.saxigp2_wvalid && dut.system_i.ps.saxigp2_wready) begin
            if (awq.size() == 0) begin $display("FAIL: HP write data before address"); errors++; end
            else begin
                logic [48:0] a = awq[0].addr + wbeat * 8;
                for (int k = 0; k < 8; k++)
                    if (dut.system_i.ps.saxigp2_wstrb[k]) shadow[a[39:0] + k] = dut.system_i.ps.saxigp2_wdata[k*8 +: 8];
                hp_wr_beats++;
                wbeat++;
                if (dut.system_i.ps.saxigp2_wlast != (wbeat == awq[0].len)) begin $display("FAIL: HP WLAST position"); errors++; end
                if (wbeat == awq[0].len) begin void'(awq.pop_front()); wbeat = 0; end
            end
        end
        if (dut.system_i.ps.saxigp2_bvalid && dut.system_i.ps.saxigp2_bready && dut.system_i.ps.saxigp2_bresp != 2'b00) hp_bad_resp++;
    end
    task automatic mem_rd8(input logic [39:0] a, output logic [7:0] d);
        d = shadow.exists(a) ? shadow[a] : 8'hxx;
    endtask

    // one striped transfer with in-place readback, checked end to end
    task automatic xfer(string tag, logic [31:0] base, int stride, int chunk, int mask, bit sync, int div);
        logic [31:0] v, cyc;
        logic [7:0] b;
        logic [7:0] txd[NCH][$];
        bit timeout = 0;
        -> ev_reset; #0; #0;
        for (int c = 0; c < NCH; c++) begin
            txd[c].delete();
            for (int i = 0; i < chunk; i++) begin
                b = $urandom;
                txd[c].push_back(b);
                mem_wr8(base + c * stride + i, b);
            end
            // guard bytes after each lane's chunk (must survive the readback)
            for (int i = chunk; i < stride; i++) mem_wr8(base + c * stride + i, 8'hEE);
        end
        wr(DMA + 'h08, base); wr(DMA + 'h0C, stride);
        wr(DMA + 'h10, base); wr(DMA + 'h14, stride);
        wr(DMA + 'h18, chunk); wr(DMA + 'h1C, mask); wr(DMA + 'h20, 0);
        wr(DMA + 'h30, 0);
        pin_mis = 0; pin_edges = 0; chk_mask = mask[NCH-1:0];
        wr(DMA + 'h00, {27'd0, sync, 1'b1, 1'b1, 1'b1, 1'b1});       // SYNC, IRQ_EN, RX_EN, TX_EN, START
        fork
            begin wait (dut.system_i.ps.pl_ps_irq0[0] === 1'b1); end
            begin #(chunk * 16 * div * 10 * 4 + 100000); timeout = 1; end
        join_any
        disable fork;
        if (timeout) begin $display("FAIL %s: no interrupt (pl_ps_irq0)", tag); errors++; end
        rd(DMA + 'h04, v);
        if (v[2:0] !== 3'b010) begin $display("FAIL %s: STATUS %08x (want DONE, !BUSY, !ERR)", tag, v); errors++; end
        rd(DMA + 'h28, cyc);
        wr(DMA + 'h04, 32'h6);
        repeat (20) @(posedge clk);
        if (dut.system_i.ps.pl_ps_irq0[0] !== 1'b0) begin $display("FAIL %s: irq stuck", tag); errors++; end
        if (awq.size() != 0 || hp_bad_resp != 0) begin
            $display("FAIL %s: DONE with %0d write bursts unfinished, %0d error responses", tag, awq.size(), hp_bad_resp); errors++;
        end
        -> ev_snap; #0; #0;
        for (int c = 0; c < NCH; c++) begin
            int e0 = errors;
            if (!mask[c]) begin
                if (snap_rx[c].size() != 0) begin $display("FAIL %s: idle lane %0d clocked", tag, c); errors++; end
                mem_rd8(base + c * stride, b);
                if (b !== txd[c][0]) begin $display("FAIL %s: masked lane %0d memory overwritten", tag, c); errors++; end
                continue;
            end
            if (snap_rx[c].size() != chunk) begin
                $display("FAIL %s: lane %0d slave got %0d of %0d bytes", tag, c, snap_rx[c].size(), chunk); errors++; continue;
            end
            if (snap_err[c] != 0 || snap_frames[c] != 1) begin
                $display("FAIL %s: lane %0d slave errors %0d frames %0d", tag, c, snap_err[c], snap_frames[c]); errors++;
            end
            for (int i = 0; i < chunk && errors == e0; i++) begin
                if (snap_rx[c][i] !== txd[c][i]) begin
                    $display("FAIL %s: lane %0d MOSI byte %0d = %02x, DDR had %02x", tag, c, i, snap_rx[c][i], txd[c][i]); errors++;
                end
                mem_rd8(base + c * stride + i, b);
                if (b !== slv_resp(c, i)) begin
                    $display("FAIL %s: lane %0d readback byte %0d in DDR = %02x, slave sent %02x", tag, c, i, b, slv_resp(c, i)); errors++;
                end
            end
            for (int i = chunk; i < stride && errors == e0; i++) begin
                mem_rd8(base + c * stride + i, b);
                if (b !== 8'hEE) begin $display("FAIL %s: lane %0d guard byte %0d overwritten (%02x)", tag, c, i, b); errors++; end
            end
        end
        rd(DMA + 'h30, v);
        if (sync && (pin_mis != 0 || v != 0)) begin
            $display("FAIL %s: lockstep broken: %0d misaligned pin cycles, SYNC_ERR %0d", tag, pin_mis, v); errors++;
        end
        if (sync && pin_edges < chunk * 16) begin $display("FAIL %s: %0d SCLK edges on the pins", tag, pin_edges); errors++; end
        $display("xfer %s: %0d B x lanes %b, %0d cycles (%0.2f Mbit/s per lane), %0d misaligned pin cycles, SYNC_ERR %0d",
                 tag, chunk, mask[NCH-1:0], cyc, chunk * 8 * 100.0 / cyc, pin_mis, v);
    endtask

    // GPIO: every bit must reach its own pin, and read back through the pad
    task automatic gpio_bidir(string name, input logic [39:0] base, int width, ref logic [31:0] pins);
        logic [31:0] v, m;
        m = (32'd1 << width) - 1;
        wr(base + 4, ~m);                                        // all outputs
        for (int k = 0; k <= width; k++) begin
            logic [31:0] pat;
            pat = (k == width) ? (32'hA5A5A5A5 & m) : (32'd1 << k);
            wr(base, pat);
            repeat (4) @(posedge clk);
            if ((pins & m) !== pat) begin $display("FAIL %s: wrote %03x, pins %03x", name, pat, pins & m); errors++; end
            rd(base, v);
            if ((v & m) !== pat) begin $display("FAIL %s: wrote %03x, read %03x", name, pat, v & m); errors++; end
        end
        wr(base, 0);
        wr(base + 4, 32'hFFFFFFFF);                              // back to inputs
        repeat (4) @(posedge clk);
        begin
            bit bad = 0;
            for (int k = 0; k < width; k++) if (pins[k] !== 1'bz) bad = 1;
            if (bad) begin $display("FAIL %s: pins not released (%b)", name, pins); errors++; end
            else $display("ok   %s: %0d pins driven one by one, read back, released", name, width);
        end
    endtask
    logic [31:0] pins_hdr, pins_p1, pins_p2, pins_p3, pins_p4;
    assign pins_hdr = {20'd0, hdr}; assign pins_p1 = {24'd0, pmod1}; assign pins_p2 = {24'd0, pmod2};
    assign pins_p3 = {24'd0, pmod3}; assign pins_p4 = {24'd0, pmod4};

    initial begin
        logic [31:0] v;
        `PS.set_debug_level_info(0);
        `PS.set_stop_on_error(0);
        `PS.por_srstb_reset(1'b1);
        #200;
        `PS.por_srstb_reset(1'b0);
        `PS.fpga_soft_reset(4'hF);
        #400;
        `PS.por_srstb_reset(1'b1);
        `PS.fpga_soft_reset(4'h0);
        repeat (200) @(posedge clk);

        // ---- reset state of the pins
        if (cs !== '1 || sclk !== '0 || mosi !== '0) begin
            $display("FAIL: SPI pins after reset: cs %b sclk %b mosi %b", cs, sclk, mosi); errors++;
        end
        if (board_out !== 3'b000) begin $display("FAIL: board_out after reset %b (fan must be on = 0)", board_out); errors++; end
        if (hdr !== 'z || pmod1 !== 'z || pmod4 !== 'z) begin $display("FAIL: GPIO pins not high-Z after reset"); errors++; end

        // ---- address map, as the firmware probes it
        expect_reg("stripe_dma ID  ", DMA + 'h2C, 32'h5344_0110);
        rd(DMA + 'h24, v);
        if (v[7:0] != NCH || v[15:8] != 2) begin $display("FAIL: DMA INFO %08x", v); errors++; end
        expect_reg("stripe_dma CTRL (lockstep on at reset)", DMA + 'h00, 32'h0000_0012);
        for (int c = 0; c < NCH; c++) begin
            expect_reg($sformatf("spi%0d ID        ", c), SPI0 + c * 'h1000 + 'h20, 32'h5350_0110);
            expect_reg($sformatf("spi%0d SCLK_DIV  ", c), SPI0 + c * 'h1000 + 'h04, 32'd2);
            // make each lane's register file distinguishable, then read all back (no aliasing)
            wr(SPI0 + c * 'h1000 + 'h0C, 16'h1000 + c);
        end
        for (int c = 0; c < NCH; c++) expect_reg($sformatf("spi%0d FRAME marker", c), SPI0 + c * 'h1000 + 'h0C, 16'h1000 + c);
        for (int c = 0; c < NCH; c++) wr(SPI0 + c * 'h1000 + 'h0C, 0);

        // ---- GPIO
        wr(GPIO_BOARD, 3'b001); repeat (4) @(posedge clk);
        if (board_out !== 3'b001) begin $display("FAIL: LED0 pin (%b)", board_out); errors++; end
        wr(GPIO_BOARD, 3'b010); repeat (4) @(posedge clk);
        if (board_out !== 3'b010) begin $display("FAIL: LED1 pin (%b)", board_out); errors++; end
        wr(GPIO_BOARD, 3'b100); repeat (4) @(posedge clk);
        if (board_out !== 3'b100) begin $display("FAIL: fan_en_b pin (%b)", board_out); errors++; end
        wr(GPIO_BOARD, 3'b000);
        $display("ok   board outputs: LED0, LED1, fan_en_b each on its own pin");
        gpio_bidir("header GPIO", GPIO_HDR, HDRW, pins_hdr);
        gpio_bidir("pmod1 GPIO", GPIO_PMOD0 + 'h00000, 8, pins_p1);
        gpio_bidir("pmod2 GPIO", GPIO_PMOD0 + 'h10000, 8, pins_p2);
        gpio_bidir("pmod3 GPIO", GPIO_PMOD0 + 'h20000, 8, pins_p3);
        gpio_bidir("pmod4 GPIO", GPIO_PMOD0 + 'h30000, 8, pins_p4);

        // ---- transfers at the reset defaults (25 MHz, mode 0), like the firmware's first job
        cfg_cpol = 0; cfg_cpha = 0; -> ev_cfg; #0;
        xfer("default 25 MHz lockstep", 32'h0010_0000, 136, 131, 4'b1111, 1, 2);
        xfer("4 KB crossing, in place", 32'h0010_0FC8, 520, 517, 4'b1111, 1, 2);
        xfer("lanes 0 and 2 only",      32'h0020_0000, 64,  61,  4'b0101, 1, 2);
        xfer("high in DDR (1.9 GB)",    32'h7800_0000, 72,  72,  4'b1111, 1, 2);
        xfer("lockstep off",            32'h0030_0000, 104, 100, 4'b1111, 0, 2);
        // ---- 50 MHz, mode 3
        for (int c = 0; c < NCH; c++) begin
            wr(SPI0 + c * 'h1000 + 'h00, 32'h3);
            wr(SPI0 + c * 'h1000 + 'h04, 32'd1);
            wr(SPI0 + c * 'h1000 + 'h10, 32'd3);
        end
        cfg_cpol = 1; cfg_cpha = 1; cfg_tco = 7ns; -> ev_cfg; #0;
        repeat (50) @(posedge clk);
        xfer("50 MHz mode 3 lockstep",  32'h0040_0000, 304, 300, 4'b1111, 1, 1);

        if (errors == 0) $display("TB_BD PASS");
        else             $display("TB_BD FAIL (%0d errors)", errors);
        $finish;
    end
    initial begin #20ms; $display("TB_BD FAIL (timeout)"); $finish; end
endmodule
