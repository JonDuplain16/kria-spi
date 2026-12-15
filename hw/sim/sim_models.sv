`timescale 1ns / 1ps
// Behavioral models for the testbenches. Not synthesizable.

// -----------------------------------------------------------------------------
// SPI slave: samples MOSI and drives MISO in any of the 4 modes, with a clock-to-out
// delay. MISO is X outside CS and between edges+tco, so a master that samples at the
// wrong time picks up X and fails the compare. Response byte i (counted over the whole
// run) is resp(i). Records every received byte and frame boundary, and checks timing.
// -----------------------------------------------------------------------------
module spi_slave_model #(parameter int ID = 0) (
    input  logic sclk,
    input  logic mosi,
    input  logic cs,
    output logic miso
);
    bit      cpol, cpha, lsb, csah;
    realtime tco = 5ns;
    logic [7:0] rx_bytes[$];
    int      frame_ends[$];      // rx_bytes.size() at each CS release
    longint  nsamp;              // MOSI bits sampled since reset
    logic [7:0] sh_in;
    realtime t_mosi_chg, t_last_edge, t_cs_on, t_last_sclk;
    realtime min_half = 1e9, min_setup = 1e9, min_cs_lead = 1e9, min_cs_lag = 1e9;
    int      errors;
    bit      quiet;              // set while the TB reconfigures polarity

    function automatic byte resp(longint i);
        return byte'((i * 29 + 8'h5A + ID * 17) ^ (i >> 8));
    endfunction
    function automatic bit resp_bit(longint g);
        byte b = resp(g / 8);
        int  k = g % 8;
        return lsb ? b[k] : b[7 - k];
    endfunction

    wire cs_act = (cs === csah);
    initial miso = 1'bx;

    task automatic reset_model();
        rx_bytes.delete(); frame_ends.delete(); nsamp = 0; errors = 0; quiet = 0;
        min_half = 1e9; min_setup = 1e9; min_cs_lead = 1e9; min_cs_lag = 1e9;
    endtask

    always @(mosi) t_mosi_chg = $realtime;

    always @(cs_act) begin
        if (cs_act) begin
            t_cs_on = $realtime;
            t_last_edge = -1;
            if (nsamp % 8 != 0) begin
                if (!quiet) $display("[%0t] SPI%0d ERROR: frame started mid-byte", $time, ID); errors++;
            end
            if (!cpha) miso <= #(tco) resp_bit(nsamp);
            else       miso <= #(tco) 1'bx;
        end else begin
            frame_ends.push_back(rx_bytes.size());
            if (nsamp % 8 != 0) begin
                if (!quiet) $display("[%0t] SPI%0d ERROR: CS released mid-byte (%0d bits)", $time, ID, nsamp % 8);
                errors++;
            end
            if (t_last_sclk > t_cs_on && ($realtime - t_last_sclk) < min_cs_lag)
                min_cs_lag = $realtime - t_last_sclk;
            miso <= #(tco) 1'bx;
        end
    end

    always @(sclk) begin
        if (cs_act && (sclk === 1'b0 || sclk === 1'b1)) begin
            bit leading = (sclk != cpol);
            bit sample  = cpha ? !leading : leading;
            if (t_last_edge >= 0 && ($realtime - t_last_edge) < min_half) min_half = $realtime - t_last_edge;
            if (t_last_edge < 0 && ($realtime - t_cs_on) < min_cs_lead) min_cs_lead = $realtime - t_cs_on;
            t_last_edge = $realtime;
            t_last_sclk = $realtime;
            if (sample) begin
                if ($realtime - t_mosi_chg < min_setup) min_setup = $realtime - t_mosi_chg;
                sh_in = lsb ? {mosi, sh_in[7:1]} : {sh_in[6:0], mosi};
                nsamp++;
                if (nsamp % 8 == 0) rx_bytes.push_back(sh_in);
            end else begin
                // shift edge: data becomes invalid now, the next bit is valid after tco
                miso <= 1'bx;
                miso <= #(tco) resp_bit(nsamp);
            end
        end else if (!cs_act && (sclk === 1'b0 || sclk === 1'b1)) begin
            t_last_sclk = $realtime;
        end
    end
endmodule

// -----------------------------------------------------------------------------
// AXI4 memory slave (64-bit) with random backpressure, read latency and response
// delay, plus protocol checks used by this design: INCR only, size 8 bytes, len <= 16,
// no 4 KB crossing, aligned addresses, WLAST on the right beat.
// -----------------------------------------------------------------------------
module axi_mem_model #(
    parameter int MEM_BYTES = 4 * 1024 * 1024,
    parameter int READY_PCT = 70          // % of cycles a ready/valid is offered
) (
    input  logic        clk,
    input  logic        rstn,
    input  logic [31:0] araddr, input logic [7:0] arlen, input logic [2:0] arsize,
    input  logic [1:0]  arburst, input logic arvalid, output logic arready,
    output logic [63:0] rdata, output logic [1:0] rresp, output logic rlast,
    output logic        rvalid, input logic rready,
    input  logic [31:0] awaddr, input logic [7:0] awlen, input logic [2:0] awsize,
    input  logic [1:0]  awburst, input logic awvalid, output logic awready,
    input  logic [63:0] wdata, input logic [7:0] wstrb, input logic wlast,
    input  logic        wvalid, output logic wready,
    output logic [1:0]  bresp, output logic bvalid, input logic bready
);
    logic [7:0] mem [MEM_BYTES];      // 4-state so X written back from MISO is caught
    int errors = 0;
    int max_rd_outstanding = 0;
    typedef struct { logic [31:0] addr; int len; } burst_t;
    burst_t rq[$], wq[$];
    int bq[$];          // cycles until each B may be sent
    int rd_wait = 0;
    int ready_pct = READY_PCT;

    function automatic void check_burst(string k, logic [31:0] a, logic [7:0] l, logic [2:0] s, logic [1:0] b);
        if (b != 2'b01) begin $display("[%0t] AXI %s ERROR: burst type %0d", $time, k, b); errors++; end
        if (s != 3'd3)  begin $display("[%0t] AXI %s ERROR: size %0d", $time, k, s); errors++; end
        if (l > 8'd15)  begin $display("[%0t] AXI %s ERROR: len %0d > 16 beats", $time, k, l + 1); errors++; end
        if (a[2:0] != 0) begin $display("[%0t] AXI %s ERROR: unaligned 0x%08x", $time, k, a); errors++; end
        if ((a >> 12) != ((a + (l + 1) * 8 - 1) >> 12)) begin
            $display("[%0t] AXI %s ERROR: 4KB crossing 0x%08x len %0d", $time, k, a, l + 1); errors++;
        end
        if (a + (l + 1) * 8 > MEM_BYTES) begin
            $display("[%0t] AXI %s ERROR: out of range 0x%08x", $time, k, a); errors++;
        end
    endfunction

    function automatic bit coin(); return ($urandom % 100) < ready_pct; endfunction

    // AR / AW acceptance
    always @(posedge clk) begin
        if (!rstn) begin
            arready <= 0; awready <= 0;
        end else begin
            if (arvalid && arready) begin
                check_burst("AR", araddr, arlen, arsize, arburst);
                rq.push_back('{araddr, arlen + 1});
                if (rq.size() > max_rd_outstanding) max_rd_outstanding = rq.size();
            end
            if (awvalid && awready) begin
                check_burst("AW", awaddr, awlen, awsize, awburst);
                wq.push_back('{awaddr, awlen + 1});
            end
            arready <= coin();
            awready <= coin();
        end
    end

    // R channel
    int rbeat = 0;
    always @(posedge clk) begin
        if (!rstn) begin
            rvalid <= 0; rlast <= 0; rresp <= 0; rbeat = 0; rd_wait = 0;
        end else begin
            if (rvalid && rready) begin
                rbeat++;
                if (rlast) begin void'(rq.pop_front()); rbeat = 0; end
                rvalid <= 0;
            end
            if (!rvalid || rready) begin
                if (rq.size() > 0 && coin()) begin
                    burst_t b = rq[0];
                    logic [31:0] a = b.addr + rbeat * 8;
                    for (int k = 0; k < 8; k++) rdata[k*8 +: 8] <= mem[a + k];
                    rvalid <= 1;
                    rlast  <= (rbeat == b.len - 1);
                    rresp  <= 2'b00;
                end
            end
        end
    end

    // W / B channels
    int wbeat = 0;
    always @(posedge clk) begin
        if (!rstn) begin
            wready <= 0; bvalid <= 0; bresp <= 0; wbeat = 0;
        end else begin
            if (wvalid && wready) begin
                if (wq.size() == 0) begin
                    $display("[%0t] AXI W ERROR: data before address", $time); errors++;
                end else begin
                    burst_t b = wq[0];
                    logic [31:0] a = b.addr + wbeat * 8;
                    for (int k = 0; k < 8; k++) if (wstrb[k]) mem[a + k] = wdata[k*8 +: 8];
                    if (wlast != (wbeat == b.len - 1)) begin
                        $display("[%0t] AXI W ERROR: WLAST=%0d on beat %0d of %0d", $time, wlast, wbeat + 1, b.len);
                        errors++;
                    end
                    wbeat++;
                    if (wbeat == b.len) begin
                        void'(wq.pop_front()); wbeat = 0;
                        bq.push_back($urandom % 8);
                    end
                end
            end
            wready <= coin();
            if (bvalid && bready) bvalid <= 0;
            foreach (bq[k]) if (bq[k] > 0) bq[k]--;
            if ((!bvalid || bready) && bq.size() > 0 && bq[0] == 0) begin
                void'(bq.pop_front());
                bvalid <= 1; bresp <= 2'b00;
            end
        end
    end
endmodule
