`timescale 1ns / 1ps
// Unit test of axis_spi_master against spi_slave_model. Prints "TB_SPI PASS" or "TB_SPI FAIL".
module tb_spi;
    logic clk = 0, rstn = 0;
    always #5 clk = ~clk;

    logic [7:0] s_tdata;  logic s_tvalid = 0, s_tready, s_tlast;
    logic [7:0] m_tdata;  logic m_tvalid, m_tready = 0, m_tlast;
    logic [5:0] awaddr, araddr; logic awvalid = 0, awready, wvalid = 0, wready, bvalid, bready = 0;
    logic [31:0] wdata, rdata; logic arvalid = 0, arready, rvalid, rready = 0;
    logic [1:0] bresp, rresp;
    wire sclk, mosi, cs, miso;

    axis_spi_master dut (
        .aclk(clk), .aresetn(rstn),
        .s_axis_tdata(s_tdata), .s_axis_tvalid(s_tvalid), .s_axis_tready(s_tready), .s_axis_tlast(s_tlast),
        .m_axis_tdata(m_tdata), .m_axis_tvalid(m_tvalid), .m_axis_tready(m_tready), .m_axis_tlast(m_tlast),
        .s_axi_awaddr(awaddr), .s_axi_awprot(3'd0), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(4'hF), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arprot(3'd0), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .spi_sclk(sclk), .spi_mosi(mosi), .spi_cs(cs), .spi_miso(miso),
        .sync_rdy(), .sync_go(1'b1), .mon_sclk(), .mon_cs());

    spi_slave_model #(.ID(5)) slv (.sclk(sclk), .mosi(mosi), .cs(cs), .miso(miso));

    int errors = 0;

    task automatic axil_wr(input [5:0] a, input [31:0] d);
        @(posedge clk); #1 awaddr = a; wdata = d; awvalid = 1; wvalid = 1;
        do @(posedge clk); while (!awready);
        #1 awvalid = 0; wvalid = 0; bready = 1;
        do @(posedge clk); while (!bvalid);
        #1 bready = 0;
    endtask
    task automatic axil_rd(input [5:0] a, output [31:0] d);
        @(posedge clk); #1 araddr = a; arvalid = 1;
        do @(posedge clk); while (!arready);
        #1 arvalid = 0; rready = 1;
        do @(posedge clk); while (!rvalid);
        d = rdata; #1 rready = 0;
    endtask

    // ---------------- stream driver / monitor
    typedef struct { logic [7:0] d; bit last; } beat_t;   // 4-state: a sampled X must fail
    beat_t txq[$];
    beat_t rxq[$];
    int tx_pct = 100, rx_pct = 100;
    always @(posedge clk) begin
        if (s_tvalid && s_tready) s_tvalid <= 0;
        if ((!s_tvalid || s_tready) && txq.size() > 0 && ($urandom % 100) < tx_pct) begin
            beat_t b = txq.pop_front();
            s_tdata <= b.d; s_tlast <= b.last; s_tvalid <= 1;
        end
        if (m_tvalid && m_tready) rxq.push_back('{m_tdata, m_tlast});
        m_tready <= ($urandom % 100) < rx_pct;
    end

    task automatic run_case(int cpol, int cpha, int lsb, int csah, int div, int frame, int loopback,
                            realtime tco, int nchunks, int maxlen, int txp, int rxp);
        byte sent[$]; int chunk_end[$]; int exp_frames[$];
        int total = 0, fpos;
        int delay = div + 2;
        logic [31:0] v;
        realtime t0, t1;
        string tag = $sformatf("mode%0d%0d lsb%0d csah%0d div%0d frame%0d loop%0d tco%0.0f tx%0d rx%0d",
                               cpol, cpha, lsb, csah, div, frame, loopback, tco, txp, rxp);
        slv.quiet = 1;
        axil_wr(6'h00, {27'd0, loopback[0], csah[0], lsb[0], cpha[0], cpol[0]});
        axil_wr(6'h04, div);
        axil_wr(6'h08, {8'd0, 8'd3, 8'd2, 8'd1});    // idle 3, hold 2, setup 1
        axil_wr(6'h0C, frame);
        axil_wr(6'h10, delay);
        axil_wr(6'h18, 0);                           // clear counters
        slv.cpol = cpol; slv.cpha = cpha; slv.lsb = lsb; slv.csah = csah; slv.tco = tco;
        repeat (20) @(posedge clk);
        slv.reset_model();
        rxq.delete();
        tx_pct = txp; rx_pct = rxp;
        for (int c = 0; c < nchunks; c++) begin
            int len = 1 + ($urandom % maxlen);
            fpos = 0;
            for (int i = 0; i < len; i++) begin
                byte d = $urandom;
                sent.push_back(d);
                txq.push_back('{d, i == len - 1});
                fpos++;
                if (i == len - 1 || (frame != 0 && fpos == frame)) begin
                    exp_frames.push_back(total + i + 1); fpos = 0;
                end
            end
            total += len;
            chunk_end.push_back(total);
        end
        t0 = $realtime;
        fork
            begin wait (rxq.size() == total); end
            begin #(total * 16 * div * 10 * 20 + 20000); end
        join_any
        disable fork;
        repeat (40) @(posedge clk);
        t1 = $realtime;
        // ---- checks
        if (rxq.size() != total) begin
            $display("FAIL %s: rx %0d of %0d bytes", tag, rxq.size(), total); errors++; return;
        end
        if (slv.rx_bytes.size() != total) begin
            $display("FAIL %s: slave got %0d of %0d bytes", tag, slv.rx_bytes.size(), total); errors++; return;
        end
        for (int i = 0; i < total; i++) begin
            logic [7:0] exp_rx = loopback ? sent[i] : slv.resp(i);
            if (slv.rx_bytes[i] !== sent[i]) begin
                $display("FAIL %s: MOSI byte %0d %02x exp %02x", tag, i, slv.rx_bytes[i], sent[i]); errors++; return;
            end
            if (rxq[i].d !== exp_rx) begin
                $display("FAIL %s: MISO byte %0d %02x exp %02x", tag, i, rxq[i].d, exp_rx); errors++; return;
            end
        end
        foreach (chunk_end[k]) if (!rxq[chunk_end[k] - 1].last) begin
            $display("FAIL %s: RX TLAST missing at byte %0d", tag, chunk_end[k] - 1); errors++; return;
        end
        begin
            int nl = 0; foreach (rxq[k]) nl += rxq[k].last;
            if (nl != nchunks) begin $display("FAIL %s: %0d RX TLASTs, expected %0d", tag, nl, nchunks); errors++; return; end
        end
        if (slv.frame_ends.size() != exp_frames.size()) begin
            $display("FAIL %s: %0d CS frames, expected %0d", tag, slv.frame_ends.size(), exp_frames.size()); errors++; return;
        end
        foreach (exp_frames[k]) if (slv.frame_ends[k] != exp_frames[k]) begin
            $display("FAIL %s: frame %0d ended at byte %0d, expected %0d", tag, k, slv.frame_ends[k], exp_frames[k]);
            errors++; return;
        end
        if (slv.errors) begin $display("FAIL %s: slave reported %0d errors", tag, slv.errors); errors++; return; end
        if (slv.min_half < div * 10 - 0.001) begin
            $display("FAIL %s: SCLK half period %0.1f ns < %0d", tag, slv.min_half, div * 10); errors++; return;
        end
        if (slv.min_setup < div * 10 - 0.001) begin
            $display("FAIL %s: MOSI setup %0.1f ns < half period", tag, slv.min_setup); errors++; return;
        end
        axil_rd(6'h18, v);
        if (v != total) begin $display("FAIL %s: BYTE_COUNT %0d != %0d", tag, v, total); errors++; return; end
        axil_rd(6'h1C, v);
        if (v != exp_frames.size()) begin $display("FAIL %s: FRAME_COUNT %0d != %0d", tag, v, exp_frames.size()); errors++; return; end
        $display("ok   %s: %0d bytes, %0d frames, half %0.0f ns, setup %0.0f ns, CS lead %0.0f lag %0.0f ns",
                 tag, total, exp_frames.size(), slv.min_half, slv.min_setup, slv.min_cs_lead, slv.min_cs_lag);
    endtask

    // continuous streaming: SCLK must never pause inside a frame when data is available
    task automatic run_gapless(int div);
        int n = 64;
        realtime t_start, t_end;
        slv.quiet = 1;
        axil_wr(6'h00, 0); axil_wr(6'h04, div); axil_wr(6'h0C, 0); axil_wr(6'h10, div + 2);
        slv.cpol = 0; slv.cpha = 0; slv.lsb = 0; slv.csah = 0; slv.tco = 2;
        repeat (20) @(posedge clk);
        slv.reset_model(); rxq.delete(); tx_pct = 100; rx_pct = 100;
        for (int i = 0; i < n; i++) txq.push_back('{byte'(i), i == n - 1});
        @(negedge cs); t_start = $realtime;
        @(posedge cs); t_end = $realtime;
        // CS active = setup(1) + 1 + n*16*div cycles + hold(max(2, div+2)) + 1
        if ((t_end - t_start) > (n * 16 * div + 2 + (div + 2) + 4) * 10) begin
            $display("FAIL gapless div%0d: CS active %0.0f ns for %0d bytes (ideal %0d ns)", div,
                     t_end - t_start, n, n * 16 * div * 10); errors++;
        end else
            $display("ok   gapless div%0d: %0d bytes in %0.0f ns of CS (ideal %0d ns) -> %0.2f Mbit/s",
                     div, n, t_end - t_start, n * 16 * div * 10, n * 8 * 1000.0 / (t_end - t_start));
        wait (rxq.size() == n);
        repeat (20) @(posedge clk);
    endtask

    initial begin
        logic [31:0] id;
        repeat (10) @(posedge clk);
        rstn = 1;
        repeat (5) @(posedge clk);
        axil_rd(6'h20, id);
        if (id != 32'h5350_0110) begin $display("FAIL ID %08x", id); errors++; end

        // full mode / order / polarity / divider sweep, both slave clock-to-out extremes
        for (int mode = 0; mode < 4; mode++)
            for (int lsb = 0; lsb < 2; lsb++)
                for (int d = 0; d < 3; d++) begin
                    int div = (d == 0) ? 1 : (d == 1) ? 2 : 5;
                    run_case(mode >> 1, mode & 1, lsb, lsb, div, 0, 0, 1.0, 3, 9, 100, 100);
                    run_case(mode >> 1, mode & 1, lsb, lsb, div, 0, 0, 0.75 * 2 * div * 10, 3, 9, 100, 100);
                end
        // CS framing every N bytes, gaps in the TX stream, RX backpressure, loopback
        run_case(0, 0, 0, 0, 2, 3, 0, 15, 4, 20, 100, 100);
        run_case(1, 1, 0, 0, 2, 2, 0, 15, 4, 20, 100, 100);
        run_case(0, 0, 0, 0, 2, 0, 0, 15, 6, 30, 30, 100);
        run_case(0, 1, 1, 0, 2, 0, 0, 15, 6, 30, 100, 20);
        run_case(1, 0, 0, 1, 3, 4, 0, 30, 6, 30, 40, 40);
        run_case(0, 0, 0, 0, 2, 0, 1, 15, 4, 40, 100, 100);
        run_case(1, 1, 1, 0, 1, 0, 1, 10, 4, 40, 60, 60);
        run_gapless(2);
        run_gapless(1);

        if (errors == 0) $display("TB_SPI PASS");
        else             $display("TB_SPI FAIL (%0d errors)", errors);
        $finish;
    end
    initial begin #50ms; $display("TB_SPI FAIL (timeout)"); $finish; end
endmodule
