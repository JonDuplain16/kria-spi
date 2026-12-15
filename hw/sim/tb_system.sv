`timescale 1ns / 1ps
// System test: axi_stripe_dma_core + NCH axis_spi_master + NCH SPI slave models + AXI memory
// with random backpressure. Each channel runs a different SPI mode. Checks that every slave
// receives exactly its chunk of the TX buffer, that MISO data lands at RX_ADDR + i*RX_STRIDE
// without touching neighbouring bytes, that the lanes run concurrently (CYCLES), and that
// the AXI traffic is protocol-clean. Prints "TB_SYSTEM PASS" or "TB_SYSTEM FAIL".
module tb_system #(parameter int NCH = 4);
    logic clk = 0, rstn = 0;
    always #5 clk = ~clk;
    localparam int DIV = 1;          // 50 MHz SCLK keeps the simulation short

    // ---------------- DMA AXI-Lite
    logic [5:0] d_awaddr, d_araddr; logic d_awvalid = 0, d_awready, d_wvalid = 0, d_wready;
    logic d_bvalid, d_bready = 0, d_arvalid = 0, d_arready, d_rvalid, d_rready = 0;
    logic [31:0] d_wdata, d_rdata; logic [1:0] d_bresp, d_rresp;
    logic irq;
    // ---------------- AXI master
    logic [31:0] araddr, awaddr; logic [7:0] arlen, awlen; logic [2:0] arsize, awsize;
    logic [1:0] arburst, awburst, rresp, bresp; logic [3:0] arcache, awcache;
    logic arvalid, arready, rlast, rvalid, rready, awvalid, awready, wlast, wvalid, wready, bvalid, bready;
    logic [63:0] rdata, wdata; logic [7:0] wstrb;
    // ---------------- streams
    wire [NCH*8-1:0] tx_tdata, rx_tdata;
    wire [NCH-1:0] tx_tvalid, tx_tready, tx_tlast, rx_tvalid, rx_tready, rx_tlast;
    // ---------------- SPI AXI-Lite (one bus per channel)
    logic [5:0]  s_awaddr [NCH]; logic [31:0] s_wdata [NCH];
    logic s_awvalid [NCH], s_awready [NCH], s_wready [NCH], s_bvalid [NCH], s_bready [NCH];
    wire [NCH-1:0] sclk, mosi, cs, miso;
    wire [NCH-1:0] sync_rdy, mon_sclk, mon_cs;
    wire sync_go;

    axi_stripe_dma_core #(.C_NUM_CH(NCH), .C_TX_FIFO_AW(6), .C_RX_FIFO_AW(6)) dma (
        .aclk(clk), .aresetn(rstn), .irq(irq),
        .s_axi_awaddr(d_awaddr), .s_axi_awvalid(d_awvalid), .s_axi_awready(d_awready),
        .s_axi_wdata(d_wdata), .s_axi_wvalid(d_wvalid), .s_axi_wready(d_wready),
        .s_axi_bresp(d_bresp), .s_axi_bvalid(d_bvalid), .s_axi_bready(d_bready),
        .s_axi_araddr(d_araddr), .s_axi_arvalid(d_arvalid), .s_axi_arready(d_arready),
        .s_axi_rdata(d_rdata), .s_axi_rresp(d_rresp), .s_axi_rvalid(d_rvalid), .s_axi_rready(d_rready),
        .m_axi_araddr(araddr), .m_axi_arlen(arlen), .m_axi_arsize(arsize), .m_axi_arburst(arburst),
        .m_axi_arcache(arcache), .m_axi_arvalid(arvalid), .m_axi_arready(arready),
        .m_axi_rdata(rdata), .m_axi_rresp(rresp), .m_axi_rlast(rlast), .m_axi_rvalid(rvalid),
        .m_axi_rready(rready),
        .m_axi_awaddr(awaddr), .m_axi_awlen(awlen), .m_axi_awsize(awsize), .m_axi_awburst(awburst),
        .m_axi_awcache(awcache), .m_axi_awvalid(awvalid), .m_axi_awready(awready),
        .m_axi_wdata(wdata), .m_axi_wstrb(wstrb), .m_axi_wlast(wlast), .m_axi_wvalid(wvalid),
        .m_axi_wready(wready), .m_axi_bresp(bresp), .m_axi_bvalid(bvalid), .m_axi_bready(bready),
        .tx_tdata(tx_tdata), .tx_tvalid(tx_tvalid), .tx_tready(tx_tready), .tx_tlast(tx_tlast),
        .rx_tdata(rx_tdata), .rx_tvalid(rx_tvalid), .rx_tready(rx_tready), .rx_tlast(rx_tlast),
        .sync_rdy(sync_rdy), .sync_go(sync_go), .mon_sclk(mon_sclk), .mon_cs(mon_cs));

    axi_mem_model #(.MEM_BYTES(4 * 1024 * 1024)) mem (
        .clk(clk), .rstn(rstn),
        .araddr(araddr), .arlen(arlen), .arsize(arsize), .arburst(arburst), .arvalid(arvalid), .arready(arready),
        .rdata(rdata), .rresp(rresp), .rlast(rlast), .rvalid(rvalid), .rready(rready),
        .awaddr(awaddr), .awlen(awlen), .awsize(awsize), .awburst(awburst), .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
        .bresp(bresp), .bvalid(bvalid), .bready(bready));

    // Per-lane slave access. Hierarchical names with a run-time index are illegal, so each
    // generate block mirrors its slave model into these TB arrays on request.
    bit      cfg_cpol[8], cfg_cpha[8], cfg_lsb[8];
    realtime cfg_tco[8];
    event    ev_cfg, ev_reset, ev_snap;
    logic [7:0] snap_rx[8][$];
    int      snap_frames[8], snap_err[8];

    task automatic slv_cfg(int c, bit cpol, bit cpha, bit lsb, realtime tco);
        cfg_cpol[c] = cpol; cfg_cpha[c] = cpha; cfg_lsb[c] = lsb; cfg_tco[c] = tco;
    endtask
    task automatic slv_apply(); -> ev_cfg;   #0; #0; endtask
    task automatic slv_reset_all(); -> ev_reset; #0; #0; endtask
    task automatic slv_snapshot(); -> ev_snap; #0; #0; endtask
    function automatic logic [7:0] slv_resp(int c, int i);    // same formula as spi_slave_model
        longint li = i;
        return byte'((li * 29 + 8'h5A + c * 17) ^ (li >> 8));
    endfunction
    genvar g;
    generate for (g = 0; g < NCH; g++) begin : ch
        logic s_wvalid_unused;
        logic [1:0] s_bresp_unused;
        axis_spi_master spi (
            .aclk(clk), .aresetn(rstn),
            .s_axis_tdata(tx_tdata[g*8 +: 8]), .s_axis_tvalid(tx_tvalid[g]), .s_axis_tready(tx_tready[g]),
            .s_axis_tlast(tx_tlast[g]),
            .m_axis_tdata(rx_tdata[g*8 +: 8]), .m_axis_tvalid(rx_tvalid[g]), .m_axis_tready(rx_tready[g]),
            .m_axis_tlast(rx_tlast[g]),
            .s_axi_awaddr(s_awaddr[g]), .s_axi_awprot(3'd0), .s_axi_awvalid(s_awvalid[g]),
            .s_axi_awready(s_awready[g]), .s_axi_wdata(s_wdata[g]), .s_axi_wstrb(4'hF),
            .s_axi_wvalid(s_awvalid[g]), .s_axi_wready(s_wready[g]), .s_axi_bresp(s_bresp_unused),
            .s_axi_bvalid(s_bvalid[g]), .s_axi_bready(s_bready[g]),
            .s_axi_araddr(6'd0), .s_axi_arprot(3'd0), .s_axi_arvalid(1'b0), .s_axi_arready(),
            .s_axi_rdata(), .s_axi_rresp(), .s_axi_rvalid(), .s_axi_rready(1'b1),
            .spi_sclk(sclk[g]), .spi_mosi(mosi[g]), .spi_cs(cs[g]), .spi_miso(miso[g]),
            .sync_rdy(sync_rdy[g]), .sync_go(sync_go), .mon_sclk(mon_sclk[g]), .mon_cs(mon_cs[g]));
        spi_slave_model #(.ID(g)) slv (.sclk(sclk[g]), .mosi(mosi[g]), .cs(cs[g]), .miso(miso[g]));
        initial begin s_awvalid[g] = 0; s_bready[g] = 0; end
        always @(ev_cfg) begin
            slv.cpol = cfg_cpol[g]; slv.cpha = cfg_cpha[g]; slv.lsb = cfg_lsb[g]; slv.csah = 0; slv.tco = cfg_tco[g];
        end
        always @(ev_reset) slv.reset_model();
        always @(ev_snap) begin
            snap_rx[g] = slv.rx_bytes; snap_frames[g] = slv.frame_ends.size(); snap_err[g] = slv.errors;
        end
    end endgenerate

    // ---------------- AXI-Lite helpers
    task automatic dma_wr(input [5:0] a, input [31:0] d);
        @(posedge clk); #1 d_awaddr = a; d_wdata = d; d_awvalid = 1; d_wvalid = 1;
        do @(posedge clk); while (!d_awready);
        #1 d_awvalid = 0; d_wvalid = 0; d_bready = 1;
        do @(posedge clk); while (!d_bvalid);
        #1 d_bready = 0;
    endtask
    task automatic dma_rd(input [5:0] a, output [31:0] d);
        @(posedge clk); #1 d_araddr = a; d_arvalid = 1;
        do @(posedge clk); while (!d_arready);
        #1 d_arvalid = 0; d_rready = 1;
        do @(posedge clk); while (!d_rvalid);
        d = d_rdata; #1 d_rready = 0;
    endtask
    task automatic spi_wr(int c, input [5:0] a, input [31:0] d);
        @(posedge clk); #1 s_awaddr[c] = a; s_wdata[c] = d; s_awvalid[c] = 1;
        do @(posedge clk); while (!s_awready[c]);
        #1 s_awvalid[c] = 0; s_bready[c] = 1;
        do @(posedge clk); while (!s_bvalid[c]);
        #1 s_bready[c] = 0;
    endtask

    int errors = 0;
    localparam int TXB = 32'h0001_0000, RXB = 32'h0020_0000;

    // ---------------- lockstep checker, on the real pins: in every aclk cycle the SCLK and
    // CS pins of all lanes in chk_mask must be equal. pin_mis counts the cycles where not.
    logic [NCH-1:0] chk_mask = '0;
    int pin_mis = 0, pin_edges = 0;
    logic sclk_ref_q = 0;
    always @(negedge clk) begin
        logic [NCH-1:0] s, c;
        s = sclk & chk_mask; c = cs & chk_mask;
        if ((s != 0 && s != chk_mask) || (c != 0 && c != chk_mask) || $isunknown(s) || $isunknown(c)) pin_mis++;
        if (chk_mask != 0 && (|s) != sclk_ref_q) pin_edges++;
        sclk_ref_q = |s;
    end
    bit xfer_sync = 0;          // CTRL.SYNC used by xfer()
    int cur_div = DIV;          // slowest SCLK divider in use (timeouts, concurrency check)
    int exp_frames = 1;         // CS frames expected per lane and transfer
    int last_pin_mis, last_sync_err, last_cyc;

    // one striped transfer + full check
    task automatic xfer(string tag, int tx_addr, int tx_stride, int rx_addr, int rx_stride, int chunk,
                        int mask, bit tx_en, bit rx_en, int fill, int ready_pct);
        logic [31:0] v, cyc;
        int nact = 0;
        mem.ready_pct = ready_pct;
        slv_reset_all();
        // guard pattern over the whole RX area (+8 bytes either side)
        for (int a = rx_addr - 8; a < rx_addr + (NCH - 1) * rx_stride + chunk + 8; a++) mem.mem[a] = 8'hEE;
        dma_wr(6'h08, tx_addr); dma_wr(6'h0C, tx_stride);
        dma_wr(6'h10, rx_addr); dma_wr(6'h14, rx_stride);
        dma_wr(6'h18, chunk);   dma_wr(6'h1C, mask);  dma_wr(6'h20, fill);
        dma_wr(6'h30, 0);                                     // clear SYNC_ERR
        pin_mis = 0; pin_edges = 0; chk_mask = mask[NCH-1:0];
        dma_wr(6'h00, {27'd0, xfer_sync, 1'b1, rx_en, tx_en, 1'b1});     // SYNC + IRQ_EN + START
        fork
            begin wait (irq === 1'b1); end
            begin #(chunk * 16 * cur_div * 10 * 10 + 50000); end
        join_any
        disable fork;
        dma_rd(6'h04, v);
        if (v[1:0] != 2'b10 || v[2]) begin
            $display("FAIL %s: STATUS %08x (want DONE, !BUSY, !ERR)", tag, v); errors++; return;
        end
        dma_rd(6'h28, cyc);
        dma_wr(6'h04, 32'h2);                                 // clear DONE
        repeat (5) @(posedge clk);
        dma_rd(6'h30, v);
        last_pin_mis = pin_mis; last_sync_err = v; last_cyc = cyc;
        if (irq !== 1'b0) begin $display("FAIL %s: irq stuck", tag); errors++; end
        slv_snapshot();
        for (int c = 0; c < NCH; c++) begin
            bit act = mask[c];
            int n = snap_rx[c].size();
            int fr = snap_frames[c] + 1000 * snap_err[c];
            nact += act;
            if (!act || chunk == 0) begin
                if (n != 0) begin $display("FAIL %s: idle ch%0d clocked %0d bytes", tag, c, n); errors++; end
                continue;
            end
            if (n != chunk) begin $display("FAIL %s: ch%0d slave got %0d of %0d", tag, c, n, chunk); errors++; continue; end
            if (fr != exp_frames) begin $display("FAIL %s: ch%0d frames/errors code %0d (want %0d)", tag, c, fr, exp_frames); errors++; end
            for (int i = 0; i < chunk; i++) begin
                logic [7:0] exp_tx = tx_en ? mem.mem[tx_addr + c * tx_stride + i] : byte'(fill);
                if (snap_rx[c][i] !== exp_tx) begin
                    $display("FAIL %s: ch%0d MOSI byte %0d = %02x exp %02x", tag, c, i, snap_rx[c][i], exp_tx);
                    errors++; break;
                end
            end
        end
        // every byte of the RX area: a lane's chunk holds its MISO data, everything else the guard
        for (int a = rx_addr - 8; a < rx_addr + (NCH - 1) * rx_stride + chunk + 8; a++) begin
            logic [7:0] exp_rx = 8'hEE;
            int owner = -1, off = 0;
            for (int c = 0; c < NCH; c++)
                if (rx_en && mask[c] && a >= rx_addr + c * rx_stride && a < rx_addr + c * rx_stride + chunk) begin
                    owner = c; off = a - (rx_addr + c * rx_stride);
                end
            if (owner >= 0) exp_rx = slv_resp(owner, off);
            if (mem.mem[a] !== exp_rx) begin
                $display("FAIL %s: RX mem[0x%06x] (lane %0d byte %0d) = %02x exp %02x", tag, a, owner, off,
                         mem.mem[a], exp_rx);
                errors++; break;
            end
        end
        if (mem.errors) begin $display("FAIL %s: AXI protocol errors %0d", tag, mem.errors); errors++; mem.errors = 0; end
        // lanes must run concurrently: total time ~ one chunk, not NCH chunks
        if (chunk >= 64 && nact > 1 && cyc > chunk * 16 * cur_div * 13 / 10 + 300 + exp_frames * 16) begin
            $display("FAIL %s: %0d cycles for %0d bytes/lane - lanes not concurrent", tag, cyc, chunk); errors++;
        end
        $display("ok   %s: chunk %0d x %0d lanes, %0d cycles (%0.1f%% of ideal SPI time), max AR outstanding %0d",
                 tag, chunk, nact, cyc, chunk ? 100.0 * (chunk * 16 * cur_div) / cyc : 0.0, mem.max_rd_outstanding);
    endtask

    // configure every lane; mode/div/lsb per lane via the arrays
    task automatic cfg_lane(int c, int mode, int div, bit lsb, int idle, int hold, int frame);
        spi_wr(c, 6'h00, {29'd0, lsb, mode[0], mode[1]});
        spi_wr(c, 6'h04, div);
        spi_wr(c, 6'h08, {8'd0, idle[7:0], hold[7:0], 8'd2});
        spi_wr(c, 6'h0C, frame);
        spi_wr(c, 6'h10, div + 2);
        slv_cfg(c, mode >> 1, mode & 1, lsb, 0.7 * 2 * div * 10);
    endtask
    task automatic cfg_all(int mode, int div, bit lsb, int idle, int hold, int frame);
        for (int c = 0; c < NCH; c++) cfg_lane(c, mode, div, lsb, idle, hold, frame);
        slv_apply();
        repeat (300) @(posedge clk);
    endtask
    // a lockstep transfer must be data-correct (xfer checks that), have cycle-identical
    // SCLK/CS pins on all active lanes, and SYNC_ERR must agree
    task automatic sync_xfer(string tag, int tx_addr, int stride, int rx_addr, int chunk, int mask, int ready_pct);
        int e0 = errors;
        int nact = $countones(mask[NCH-1:0]);
        xfer_sync = 1;
        xfer(tag, tx_addr, stride, rx_addr, stride, chunk, mask, 1, 1, 0, ready_pct);
        if (last_pin_mis != 0) begin
            $display("FAIL %s: SCLK/CS pins differed between lanes in %0d cycles", tag, last_pin_mis); errors++;
        end
        if (last_sync_err != 0) begin $display("FAIL %s: SYNC_ERR = %0d", tag, last_sync_err); errors++; end
        if (chunk > 0 && nact > 0 && pin_edges < chunk * 16) begin
            $display("FAIL %s: only %0d SCLK edges seen by the checker", tag, pin_edges); errors++;
        end
        if (errors == e0) $display("ok   %s: lockstep, 0 misaligned cycles over %0d SCLK edges", tag, pin_edges);
    endtask

    task automatic lockstep_tests();
        int all = (1 << NCH) - 1;
        int sub = 'b0101_0101 & all;
        logic [31:0] v;
        // ---- identical settings on every lane: all modes, dividers, bit orders
        for (int mode = 0; mode < 4; mode++) begin
            int div = (mode == 0) ? 1 : (mode == 1) ? 2 : (mode == 2) ? 3 : 1;
            cfg_all(mode, div, mode[0], 4, 4, 0); cur_div = div;
            sync_xfer($sformatf("sync mode%0d div%0d", mode, div), TXB, 1000, RXB, 993, all, 100);
            sync_xfer($sformatf("sync mode%0d div%0d starved", mode, div), TXB + 8, 600, RXB + 16, 600, all, 15);
        end
        cfg_all(0, 1, 0, 4, 4, 0); cur_div = 1;
        sync_xfer("sync tiny",     TXB, 8,    RXB, 1,    all, 100);
        sync_xfer("sync zero",     TXB, 8,    RXB, 0,    all, 100);
        sync_xfer("sync big",      TXB, 4104, RXB, 4100, all, 100);
        sync_xfer("sync big slow", TXB, 4104, RXB, 4100, all, 30);
        sync_xfer("sync mask",     TXB, 512,  RXB, 500,  sub, 50);
        // CS framed every 3 bytes (many frame starts, all must coincide)
        cfg_all(3, 2, 0, 3, 2, 3); cur_div = 2; exp_frames = 100;
        sync_xfer("sync frame3",   TXB, 304,  RXB, 300,  all, 40);
        exp_frames = 1; cur_div = 1;
        // one lane alone with a long CS idle time, then all lanes at once: the lane that is
        // still in its inter-frame gap must hold the others back
        cfg_all(0, 1, 0, 250, 4, 0);
        sync_xfer("sync lane0 only", TXB, 64, RXB, 40, 1, 100);
        sync_xfer("sync after solo", TXB, 64, RXB, 40, all, 100);
        sync_xfer("sync after solo 2", TXB, 64, RXB, 33, all, 100);
        cfg_all(0, 1, 0, 4, 4, 0);
        // ---- the checker has teeth: the same transfers without lockstep are NOT aligned
        if (NCH > 1) begin
            xfer_sync = 0;
            xfer("free-run starved", TXB + 8, 600, RXB + 16, 600, 600, all, 1, 1, 0, 15);
            if (last_pin_mis == 0) begin $display("FAIL: free-running lanes were aligned (checker blind?)"); errors++; end
            else $display("ok   without lockstep: %0d misaligned cycles (as expected)", last_pin_mis);
            if (last_sync_err != 0) begin $display("FAIL: SYNC_ERR counted outside lockstep"); errors++; end
            // different CPOL on one lane in lockstep: data still right, SYNC_ERR must flag it
            cfg_lane(NCH - 1, 2, 1, 0, 4, 4, 0); slv_apply(); repeat (300) @(posedge clk);
            xfer_sync = 1;
            xfer("sync mixed cpol", TXB, 304, RXB, 304, 300, all, 1, 1, 0, 70);
            if (last_sync_err == 0) begin $display("FAIL: SYNC_ERR blind to a CPOL mismatch"); errors++; end
            else $display("ok   SYNC_ERR flags mismatched settings (%0d cycles)", last_sync_err);
            // different dividers in lockstep: bytes start together, no deadlock, data right
            cfg_all(0, 1, 0, 4, 4, 0);
            cfg_lane(0, 0, 3, 0, 4, 4, 0); slv_apply(); repeat (300) @(posedge clk); cur_div = 3;
            xfer("sync mixed div", TXB, 304, RXB, 304, 300, all, 1, 1, 0, 70);
            if (last_cyc < 300 * 16 * 3) begin $display("FAIL: mixed div finished too fast (%0d)", last_cyc); errors++; end
        end
        cfg_all(0, 1, 0, 4, 4, 0); cur_div = 1;
        // CTRL.SYNC reads back
        dma_rd(6'h00, v);
        if (v[4] !== 1'b1) begin $display("FAIL: CTRL.SYNC readback %08x", v); errors++; end
        xfer_sync = 0;
    endtask

    initial begin
        logic [31:0] v;
        for (int i = 0; i < 4 * 1024 * 1024; i++) mem.mem[i] = $urandom;   // TX data
        repeat (10) @(posedge clk);
        rstn = 1;
        repeat (5) @(posedge clk);
        dma_rd(6'h2C, v);
        if (v != 32'h5344_0110) begin $display("FAIL DMA ID %08x", v); errors++; end
        dma_rd(6'h24, v);
        if (v[7:0] != NCH) begin $display("FAIL INFO %08x", v); errors++; end
        // every lane a different SPI mode; MISO sampled at the default (latest safe) point
        for (int c = 0; c < NCH; c++) begin
            int mode = c % 4;
            spi_wr(c, 6'h00, {29'd0, c[2] & 1'b1, mode[0], mode[1]});   // [2] LSB [1] CPHA [0] CPOL
            spi_wr(c, 6'h04, DIV);
            spi_wr(c, 6'h10, DIV + 2);
            slv_cfg(c, mode >> 1, mode & 1, c[2], 0.7 * 2 * DIV * 10);
        end
        slv_apply();
        repeat (20) @(posedge clk);

        xfer("tiny",        TXB,          8,     RXB,          8,     1,    '1, 1, 1, 0,    100);
        xfer("odd7",        TXB,          16,    RXB,          16,    7,    '1, 1, 1, 0,    70);
        xfer("word",        TXB,          8,     RXB,          8,     8,    '1, 1, 1, 0,    70);
        xfer("word+1",      TXB,          16,    RXB,          24,    9,    '1, 1, 1, 0,    50);
        xfer("contig",      TXB,          104,   RXB,          104,   100,  '1, 1, 1, 0,    70);
        xfer("4k-cross",    32'h1_0FF8,   1000,  32'h20_0FF0,  1024,  1000, '1, 1, 1, 0,    70);
        xfer("big",         TXB,          4104,  RXB,          4104,  4100, '1, 1, 1, 0,    100);
        xfer("backpress",   TXB + 4096,   2048,  RXB + 8,      2056,  2000, '1, 1, 1, 0,    15);
        xfer("tx-only",     TXB,          512,   RXB,          512,   500,  '1, 1, 0, 0,    70);
        xfer("read-only",   TXB,          512,   RXB,          512,   300,  '1, 0, 1, 8'hA5, 70);
        xfer("mask-odd",    TXB,          256,   RXB,          256,   200,  'b0101_0101 & ((1 << NCH) - 1), 1, 1, 0, 70);
        xfer("zero-len",    TXB,          8,     RXB,          8,     0,    '1, 1, 1, 0,    70);
        xfer("again",       TXB + 8,      800,   RXB + 64,     800,   777,  '1, 1, 1, 0,    40);

        lockstep_tests();

        // START while busy must be refused and flagged, the running transfer unaffected
        dma_wr(6'h18, 400); dma_wr(6'h1C, '1);
        dma_wr(6'h00, 32'h3);
        dma_wr(6'h00, 32'h3);
        dma_rd(6'h04, v);
        if (!v[0] || !v[3]) begin $display("FAIL busy-start: STATUS %08x", v); errors++; end
        else $display("ok   START while busy refused (STATUS %08x)", v);
        do dma_rd(6'h04, v); while (v[0]);
        dma_wr(6'h04, 32'hE);

        if (errors == 0) $display("TB_SYSTEM PASS (NCH=%0d)", NCH);
        else             $display("TB_SYSTEM FAIL (NCH=%0d, %0d errors)", NCH, errors);
        $finish;
    end
    initial begin #200ms; $display("TB_SYSTEM FAIL (timeout)"); $finish; end
endmodule
