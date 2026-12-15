`timescale 1ns / 1ps
// -----------------------------------------------------------------------------
// axi_stripe_dma_core -- N-channel "striping" DMA between DDR and N AXI-Stream lanes.
//
// One START moves CHUNK_LEN bytes per channel, all channels concurrently:
//   TX: channel i reads  TX_ADDR + i*TX_STRIDE .. +CHUNK_LEN-1  -> tx stream i (bytes,
//       TLAST on the last byte). With TX_EN=0 no memory is read and FILL is sent instead
//       (read-only SPI transfers).
//   RX: rx stream i is always consumed. With RX_EN=1 its bytes are written to
//       RX_ADDR + i*RX_STRIDE. The RX TLAST of every active channel is the completion
//       event, so DONE means "every byte has been fully clocked out (and written back)".
//
// Memory side: one 64-bit AXI4 master, INCR bursts of <= C_MAX_BURST beats that never
// cross a 4 KB boundary (AXI3/HP-port safe). Reads are issued round-robin to whichever
// channel has FIFO credit, with up to 4 bursts outstanding; channel FIFOs therefore stay
// full and all lanes stream in parallel. Addresses and strides must be 8-byte aligned;
// CHUNK_LEN may be any byte count.
//
// Lockstep: with CTRL.SYNC set, sync_go = AND of sync_rdy over the channels of CH_MASK while a
// transfer runs (1 otherwise). Wired to axis_spi_master sync_rdy / sync_go, every lane then
// loads each byte on the same aclk cycle, so lanes with identical SPI settings produce
// cycle-identical SCLK and CS (one SCLK wire can serve all slaves). All lanes of a transfer
// carry the same number of bytes, so no lane can wait for a finished one. SYNC_ERR counts
// the aclk cycles in which mon_sclk or mon_cs differed between the active lanes of a
// lockstep transfer: 0 = the waveforms were identical.
//
// Registers (AXI4-Lite):
//   0x00 CTRL      [0] START (write 1)  [1] TX_EN  [2] RX_EN  [3] IRQ_EN  [4] SYNC (lockstep)
//   0x04 STATUS    [0] BUSY  [1] DONE (W1C)  [2] AXI_ERR (W1C)  [3] START_WHILE_BUSY (W1C)
//   0x08 TX_ADDR   0x0C TX_STRIDE   0x10 RX_ADDR   0x14 RX_STRIDE
//   0x18 CHUNK_LEN (bytes per channel)
//   0x1C CH_MASK   channels taking part (bit i = channel i), reset = all
//   0x20 FILL      byte sent when TX_EN=0
//   0x24 INFO      [7:0] NUM_CH [15:8] version [23:16] log2 TX FIFO [31:24] log2 RX FIFO
//   0x28 CYCLES    aclk cycles from START to DONE of the last transfer
//   0x2C ID        0x53440110 ("SD" v1.10)
//   0x30 SYNC_ERR  misaligned cycles seen in lockstep transfers (saturating, any write clears)
// irq = DONE & IRQ_EN (level).
// -----------------------------------------------------------------------------
module axi_stripe_dma_core #(
    parameter integer C_NUM_CH      = 4,
    parameter integer C_TX_FIFO_AW  = 9,       // per-channel TX FIFO depth = 2**AW x 64 bit
    parameter integer C_RX_FIFO_AW  = 9,
    parameter integer C_MAX_BURST   = 16,      // beats (1..16)
    parameter [3:0]   C_AXI_CACHE   = 4'b0011,
    parameter integer C_SYNC_DEFAULT = 1,      // reset value of CTRL.SYNC
    parameter integer C_S_AXI_ADDR_WIDTH = 6
) (
    input  wire        aclk,
    input  wire        aresetn,
    output wire        irq,

    input  wire [C_S_AXI_ADDR_WIDTH-1:0] s_axi_awaddr,
    input  wire        s_axi_awvalid,
    output wire        s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire        s_axi_wvalid,
    output wire        s_axi_wready,
    output wire [1:0]  s_axi_bresp,
    output reg         s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [C_S_AXI_ADDR_WIDTH-1:0] s_axi_araddr,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,
    output reg  [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output reg         s_axi_rvalid,
    input  wire        s_axi_rready,

    output reg  [31:0] m_axi_araddr,
    output reg  [7:0]  m_axi_arlen,
    output wire [2:0]  m_axi_arsize,
    output wire [1:0]  m_axi_arburst,
    output wire [3:0]  m_axi_arcache,
    output reg         m_axi_arvalid,
    input  wire        m_axi_arready,
    input  wire [63:0] m_axi_rdata,
    input  wire [1:0]  m_axi_rresp,
    input  wire        m_axi_rlast,
    input  wire        m_axi_rvalid,
    output wire        m_axi_rready,
    output reg  [31:0] m_axi_awaddr,
    output reg  [7:0]  m_axi_awlen,
    output wire [2:0]  m_axi_awsize,
    output wire [1:0]  m_axi_awburst,
    output wire [3:0]  m_axi_awcache,
    output reg         m_axi_awvalid,
    input  wire        m_axi_awready,
    output wire [63:0] m_axi_wdata,
    output wire [7:0]  m_axi_wstrb,
    output wire        m_axi_wlast,
    output wire        m_axi_wvalid,
    input  wire        m_axi_wready,
    input  wire [1:0]  m_axi_bresp,
    input  wire        m_axi_bvalid,
    output wire        m_axi_bready,

    output wire [C_NUM_CH*8-1:0] tx_tdata,
    output wire [C_NUM_CH-1:0]   tx_tvalid,
    input  wire [C_NUM_CH-1:0]   tx_tready,
    output wire [C_NUM_CH-1:0]   tx_tlast,
    input  wire [C_NUM_CH*8-1:0] rx_tdata,
    input  wire [C_NUM_CH-1:0]   rx_tvalid,
    output wire [C_NUM_CH-1:0]   rx_tready,
    input  wire [C_NUM_CH-1:0]   rx_tlast,

    input  wire [C_NUM_CH-1:0]   sync_rdy,
    output wire                  sync_go,
    input  wire [C_NUM_CH-1:0]   mon_sclk,
    input  wire [C_NUM_CH-1:0]   mon_cs
);
    localparam integer N   = C_NUM_CH;
    localparam integer CHW = (N <= 1) ? 1 : $clog2(N);
    localparam integer TXD = 1 << C_TX_FIFO_AW;
    localparam integer RXD = 1 << C_RX_FIFO_AW;
    localparam [31:0]  ID_VALUE = 32'h5344_0110;

    assign m_axi_arsize  = 3'b011;
    assign m_axi_arburst = 2'b01;
    assign m_axi_arcache = C_AXI_CACHE;
    assign m_axi_awsize  = 3'b011;
    assign m_axi_awburst = 2'b01;
    assign m_axi_awcache = C_AXI_CACHE;
    assign m_axi_rready  = 1'b1;     // FIFO space is reserved before every AR
    assign m_axi_bready  = 1'b1;

    // ------------------------------------------------------------------ AXI-Lite
    reg        r_tx_en, r_rx_en, r_irq_en, r_sync;
    reg        sync_err_clr;
    reg [31:0] sync_err;
    reg [31:0] r_tx_addr, r_tx_stride, r_rx_addr, r_rx_stride, r_chunk;
    reg [N-1:0] r_mask;
    reg [7:0]  r_fill;
    reg        busy, done_f, err_f, sbusy_f;
    reg [31:0] cycles, cycles_last;
    reg        start_req;

    wire wr_en = s_axi_awvalid & s_axi_wvalid & ~s_axi_bvalid;
    wire rd_en = s_axi_arvalid & ~s_axi_rvalid;
    assign s_axi_awready = wr_en;
    assign s_axi_wready  = wr_en;
    assign s_axi_arready = rd_en;
    assign s_axi_bresp   = 2'b00;
    assign s_axi_rresp   = 2'b00;
    wire [3:0] wa = s_axi_awaddr[5:2];
    wire [3:0] ra = s_axi_araddr[5:2];

    wire set_err;         // from the engines
    wire xfer_done;       // pulse

    always @(posedge aclk) begin
        start_req <= 1'b0;
        sync_err_clr <= 1'b0;
        if (!aresetn) begin
            s_axi_bvalid <= 1'b0;
            r_tx_en <= 1'b1; r_rx_en <= 1'b0; r_irq_en <= 1'b0; r_sync <= (C_SYNC_DEFAULT != 0);
            r_tx_addr <= 32'd0; r_tx_stride <= 32'd0; r_rx_addr <= 32'd0; r_rx_stride <= 32'd0;
            r_chunk <= 32'd0; r_mask <= {N{1'b1}}; r_fill <= 8'd0;
            done_f <= 1'b0; err_f <= 1'b0; sbusy_f <= 1'b0;
        end else begin
            if (xfer_done) done_f <= 1'b1;
            if (set_err)   err_f  <= 1'b1;
            if (wr_en) begin
                s_axi_bvalid <= 1'b1;
                case (wa)
                    4'h0: begin
                        {r_sync, r_irq_en, r_rx_en, r_tx_en} <= s_axi_wdata[4:1];
                        if (s_axi_wdata[0]) begin
                            if (busy) sbusy_f <= 1'b1;
                            else begin start_req <= 1'b1; done_f <= 1'b0; end
                        end
                    end
                    4'h1: begin
                        if (s_axi_wdata[1]) done_f  <= 1'b0;
                        if (s_axi_wdata[2]) err_f   <= 1'b0;
                        if (s_axi_wdata[3]) sbusy_f <= 1'b0;
                    end
                    4'h2: r_tx_addr   <= {s_axi_wdata[31:3], 3'b000};
                    4'h3: r_tx_stride <= {s_axi_wdata[31:3], 3'b000};
                    4'h4: r_rx_addr   <= {s_axi_wdata[31:3], 3'b000};
                    4'h5: r_rx_stride <= {s_axi_wdata[31:3], 3'b000};
                    4'h6: r_chunk     <= s_axi_wdata;
                    4'h7: r_mask      <= s_axi_wdata[N-1:0];
                    4'h8: r_fill      <= s_axi_wdata[7:0];
                    4'hC: sync_err_clr <= 1'b1;
                    default: ;
                endcase
            end else if (s_axi_bready) begin
                s_axi_bvalid <= 1'b0;
            end
        end
    end

    always @(posedge aclk) begin
        if (!aresetn) begin
            s_axi_rvalid <= 1'b0;
        end else if (rd_en) begin
            s_axi_rvalid <= 1'b1;
            case (ra)
                4'h0: s_axi_rdata <= {27'd0, r_sync, r_irq_en, r_rx_en, r_tx_en, 1'b0};
                4'h1: s_axi_rdata <= {28'd0, sbusy_f, err_f, done_f, busy};
                4'h2: s_axi_rdata <= r_tx_addr;
                4'h3: s_axi_rdata <= r_tx_stride;
                4'h4: s_axi_rdata <= r_rx_addr;
                4'h5: s_axi_rdata <= r_rx_stride;
                4'h6: s_axi_rdata <= r_chunk;
                4'h7: s_axi_rdata <= {{(32-N){1'b0}}, r_mask};
                4'h8: s_axi_rdata <= {24'd0, r_fill};
                4'h9: s_axi_rdata <= {C_RX_FIFO_AW[7:0], C_TX_FIFO_AW[7:0], 8'h02, N[7:0]};
                4'hA: s_axi_rdata <= cycles_last;
                4'hB: s_axi_rdata <= ID_VALUE;
                4'hC: s_axi_rdata <= sync_err;
                default: s_axi_rdata <= 32'd0;
            endcase
        end else if (s_axi_rready) begin
            s_axi_rvalid <= 1'b0;
        end
    end
    assign irq = done_f & r_irq_en;

    // ------------------------------------------------------------------ control
    // latched per transfer
    reg         c_tx_en, c_rx_en, c_sync;
    reg  [N-1:0] c_mask;
    reg  [7:0]  c_fill;
    reg  [31:0] c_chunk;
    reg         run;            // engines running (after address init)
    reg         init_go;        // one-cycle pulse: per-channel counters load
    reg         init_busy;
    reg  [CHW:0] init_idx;
    reg  [31:0] acc_tx, acc_rx;
    reg         start_pulse;    // per-channel counter init
    wire [N-1:0] ch_done;
    wire         wr_idle;
    reg  [3:0]  b_out;          // outstanding write responses
    reg         done_chk;

    always @(posedge aclk) begin
        start_pulse <= 1'b0;
        if (!aresetn) begin
            busy <= 1'b0; run <= 1'b0; init_busy <= 1'b0; init_idx <= 0; c_sync <= 1'b0;
            cycles <= 32'd0; cycles_last <= 32'd0; done_chk <= 1'b0;
        end else begin
            if (busy) cycles <= cycles + 32'd1;
            if (start_req && !busy) begin
                busy      <= 1'b1;
                init_busy <= 1'b1;
                init_idx  <= 0;
                acc_tx    <= r_tx_addr;
                acc_rx    <= r_rx_addr;
                c_tx_en   <= r_tx_en;
                c_rx_en   <= r_rx_en;
                c_sync    <= r_sync;
                c_mask    <= r_mask;
                c_fill    <= r_fill;
                c_chunk   <= r_chunk;
                cycles    <= 32'd1;
                start_pulse <= 1'b1;
            end
            if (init_busy) begin
                acc_tx   <= acc_tx + r_tx_stride;
                acc_rx   <= acc_rx + r_rx_stride;
                init_idx <= init_idx + 1'b1;
                if (init_idx == N - 1) begin
                    init_busy <= 1'b0;
                    run       <= 1'b1;
                end
            end
            // completion: every channel finished and the write engine drained
            done_chk <= run && (&ch_done) && wr_idle && (b_out == 4'd0);
            if (run && done_chk && (&ch_done) && wr_idle && (b_out == 4'd0)) begin
                run         <= 1'b0;
                busy        <= 1'b0;
                cycles_last <= cycles;
            end
        end
    end
    assign xfer_done = run && done_chk && (&ch_done) && wr_idle && (b_out == 4'd0);

    // ------------------------------------------------------------------ lockstep
    // c_mask / c_sync are latched with busy, N+ cycles before the first TX byte is offered.
    wire         sync_on = busy & c_sync;
    assign       sync_go = ~sync_on | (&(sync_rdy | ~c_mask));
    wire [N-1:0] mon_s   = mon_sclk & c_mask;
    wire [N-1:0] mon_c   = mon_cs   & c_mask;
    reg          sync_mis;
    always @(posedge aclk) begin
        sync_mis <= sync_on & (((mon_s != {N{1'b0}}) & (mon_s != c_mask)) |
                               ((mon_c != {N{1'b0}}) & (mon_c != c_mask)));
        if (!aresetn || sync_err_clr) sync_err <= 32'd0;
        else if (sync_mis && sync_err != 32'hFFFF_FFFF) sync_err <= sync_err + 32'd1;
    end

    // ------------------------------------------------------------------ per-channel
    wire [N-1:0]     rd_elig;
    wire [N*5-1:0]   rd_blen;
    wire [N*32-1:0]  rd_addr_f;
    wire [N-1:0]     wr_elig;
    wire [N*5-1:0]   wr_blen;
    wire [N*32-1:0]  wr_addr_f;
    wire [N*72-1:0]  rxf_dout;
    wire [N-1:0]     rxf_valid;

    // read-engine handshakes towards the channels
    wire             ar_issue = m_axi_arvalid & m_axi_arready;   // AR handshake
    reg  [CHW-1:0]   ar_ch;
    reg  [4:0]       ar_blen;
    wire [CHW-1:0]   rq_head_ch;
    wire             rq_nonempty;
    // write-engine
    reg  [CHW-1:0]   aw_ch;
    reg  [4:0]       aw_blen;
    wire             aw_hs = m_axi_awvalid & m_axi_awready;
    wire             w_hs  = m_axi_wvalid & m_axi_wready;

    genvar g;
    generate for (g = 0; g < N; g = g + 1) begin : ch
        wire active = c_mask[g];

        // ---------------- TX: memory -> FIFO -> bytes
        reg  [31:0] rd_addr;
        reg  [28:0] rd_left;            // beats still to request
        reg  [C_TX_FIFO_AW:0] credit;   // free, unreserved FIFO words
        reg  [31:0] bytes_left;         // bytes still to send on the stream
        reg  [2:0]  lane;
        wire        txf_wr = m_axi_rvalid & rq_nonempty & (rq_head_ch == g);
        wire [63:0] txf_dout;
        wire        txf_valid;
        wire        tx_hs  = tx_tvalid[g] & tx_tready[g];
        wire        txf_rd = tx_hs & c_tx_en & ((lane == 3'd7) | (bytes_left == 32'd1));
        wire        my_ar  = ar_issue & (ar_ch == g);
        wire        my_init = init_busy & (init_idx == g);

        sdma_fifo #(.W(64), .AW(C_TX_FIFO_AW)) u_txf (
            .clk(aclk), .rst(~aresetn), .wr_en(txf_wr), .wr_data(m_axi_rdata),
            .rd_en(txf_rd), .rd_data(txf_dout), .rd_valid(txf_valid), .count());

        always @(posedge aclk) begin
            if (!aresetn) begin
                rd_left <= 29'd0; bytes_left <= 32'd0; credit <= TXD; lane <= 3'd0;
            end else begin
                if (start_pulse) begin
                    rd_left    <= (r_tx_en && r_mask[g]) ? (r_chunk[31:3] + (r_chunk[2:0] != 3'd0)) : 29'd0;
                    bytes_left <= r_mask[g] ? r_chunk : 32'd0;
                    credit     <= TXD;
                    lane       <= 3'd0;
                end else begin
                    if (my_ar) begin
                        rd_addr <= rd_addr + {24'd0, ar_blen, 3'b000};
                        rd_left <= rd_left - {24'd0, ar_blen};
                    end
                    credit <= credit - (my_ar ? ar_blen : 5'd0) + txf_rd;
                    if (tx_hs) begin
                        bytes_left <= bytes_left - 32'd1;
                        lane       <= lane + 3'd1;
                    end
                end
                if (my_init) rd_addr <= acc_tx;
            end
        end

        // registered eligibility for the read arbiter
        // burst length = min(C_MAX_BURST, beats left, beats to the 4 KB boundary). A 4 KB
        // boundary can only clip a burst inside the last 128 bytes of a page (addr[11:7]
        // all ones); beats-left only matters when it is < 32. Kept shallow for timing.
        wire       near4k  = &rd_addr[11:7];
        wire [4:0] to4k    = 5'd16 - {1'b0, rd_addr[6:3]};
        wire [4:0] lim1    = (near4k && to4k < C_MAX_BURST) ? to4k : C_MAX_BURST[4:0];
        wire       left_lo = (rd_left[28:5] == 24'd0);
        wire [4:0] lim     = (left_lo && rd_left[4:0] < lim1) ? rd_left[4:0] : lim1;
        reg        rd_elig_r;
        reg  [4:0] rd_blen_r;
        always @(posedge aclk) begin
            rd_elig_r <= run & c_tx_en & active & (rd_left != 29'd0) & (credit >= lim);
            rd_blen_r <= lim;
        end
        assign rd_elig[g]          = rd_elig_r;
        assign rd_blen[g*5 +: 5]   = rd_blen_r;
        assign rd_addr_f[g*32 +: 32] = rd_addr;

        assign tx_tvalid[g] = run & active & (bytes_left != 32'd0) & (~c_tx_en | txf_valid);
        assign tx_tdata[g*8 +: 8] = c_tx_en ? txf_dout[lane*8 +: 8] : c_fill;
        assign tx_tlast[g]  = (bytes_left == 32'd1);

        // ---------------- RX: bytes -> FIFO -> memory
        reg  [31:0] wr_addr;
        reg  [2:0]  rlane;
        reg  [63:0] acc;
        reg  [7:0]  strb;
        reg         got_last;
        wire [C_RX_FIFO_AW:0] rxf_count;
        wire        rx_hs   = rx_tvalid[g] & rx_tready[g];
        wire [7:0]  strb_n  = strb | (8'd1 << rlane);
        reg  [63:0] acc_n;
        integer k;
        always @(*) begin
            for (k = 0; k < 8; k = k + 1)
                acc_n[k*8 +: 8] = (rlane == k) ? rx_tdata[g*8 +: 8] : acc[k*8 +: 8];
        end
        wire        rxf_wr  = rx_hs & c_rx_en & ((rlane == 3'd7) | rx_tlast[g]);
        wire        my_w    = w_hs & (aw_ch == g);
        assign rx_tready[g] = run & active & ~got_last & (~c_rx_en | (rxf_count < RXD - 1));

        sdma_fifo #(.W(72), .AW(C_RX_FIFO_AW)) u_rxf (
            .clk(aclk), .rst(~aresetn), .wr_en(rxf_wr), .wr_data({strb_n, acc_n}),
            .rd_en(my_w), .rd_data(rxf_dout[g*72 +: 72]), .rd_valid(rxf_valid[g]), .count(rxf_count));

        always @(posedge aclk) begin
            if (!aresetn) begin
                rlane <= 3'd0; strb <= 8'd0; got_last <= 1'b1;
            end else begin
                if (start_pulse) begin
                    rlane <= 3'd0; strb <= 8'd0;
                    got_last <= ~r_mask[g] | (r_chunk == 32'd0);
                end else if (rx_hs) begin
                    if ((rlane == 3'd7) | rx_tlast[g]) begin
                        rlane <= 3'd0; strb <= 8'd0;
                    end else begin
                        rlane <= rlane + 3'd1; strb <= strb_n; acc <= acc_n;
                    end
                    if (rx_tlast[g]) got_last <= 1'b1;
                end
                if (my_init) wr_addr <= acc_rx;
                else if (aw_hs && aw_ch == g) wr_addr <= wr_addr + {24'd0, aw_blen, 3'b000};
            end
        end

        wire       wnear4k = &wr_addr[11:7];
        wire [4:0] wto4k   = 5'd16 - {1'b0, wr_addr[6:3]};
        wire [4:0] wcap    = (wnear4k && wto4k < C_MAX_BURST) ? wto4k : C_MAX_BURST[4:0];
        reg        wr_elig_r;
        reg  [4:0] wr_blen_r;
        always @(posedge aclk) begin
            wr_elig_r <= run & c_rx_en & active & ((rxf_count >= wcap) | (got_last & (rxf_count != 0)));
            wr_blen_r <= (rxf_count >= wcap) ? wcap : rxf_count[4:0];
        end
        assign wr_elig[g]            = wr_elig_r;
        assign wr_blen[g*5 +: 5]     = wr_blen_r;
        assign wr_addr_f[g*32 +: 32] = wr_addr;

        assign ch_done[g] = (bytes_left == 32'd0) & got_last & (rxf_count == 0);
    end endgenerate

    // ------------------------------------------------------------------ read engine
    // queue of channels with outstanding read bursts (in-order AXI read data)
    reg  [CHW-1:0] rq [0:3];
    reg  [1:0]     rq_wp, rq_rp;
    reg  [2:0]     rq_cnt;
    assign rq_head_ch  = rq[rq_rp];
    assign rq_nonempty = (rq_cnt != 3'd0);
    wire   r_last_hs   = m_axi_rvalid & m_axi_rlast;

    localparam [1:0] R_PICK = 2'd0, R_ADDR = 2'd1, R_COOL = 2'd2;
    reg [1:0]     rstate;
    reg [CHW-1:0] rr_ptr;
    reg           rsel_ok;
    reg [CHW-1:0] rsel;
    integer i;
    // round-robin pick: first eligible channel after rr_ptr
    always @(*) begin
        rsel_ok = 1'b0;
        rsel    = {CHW{1'b0}};
        for (i = N; i >= 1; i = i - 1) begin
            if (rd_elig[(rr_ptr + i) % N]) begin
                rsel_ok = 1'b1;
                rsel    = (rr_ptr + i) % N;
            end
        end
    end

    always @(posedge aclk) begin
        if (!aresetn) begin
            rstate <= R_PICK; m_axi_arvalid <= 1'b0; rr_ptr <= N - 1;
            rq_wp <= 2'd0; rq_rp <= 2'd0; rq_cnt <= 3'd0;
        end else begin
            case (rstate)
            R_PICK: if (rsel_ok && rq_cnt < 3'd4) begin
                        ar_ch         <= rsel;
                        ar_blen       <= rd_blen[rsel*5 +: 5];
                        m_axi_araddr  <= rd_addr_f[rsel*32 +: 32];
                        m_axi_arlen   <= {3'd0, rd_blen[rsel*5 +: 5]} - 8'd1;
                        m_axi_arvalid <= 1'b1;
                        rr_ptr        <= rsel;
                        rstate        <= R_ADDR;
                    end
            R_ADDR: if (m_axi_arready) begin
                        m_axi_arvalid <= 1'b0;
                        rstate        <= R_COOL;
                    end
            default: rstate <= R_PICK;
            endcase
            if (m_axi_arvalid && m_axi_arready) rq[rq_wp] <= ar_ch;
            if (m_axi_arvalid && m_axi_arready) rq_wp <= rq_wp + 2'd1;
            if (r_last_hs) rq_rp <= rq_rp + 2'd1;
            rq_cnt <= rq_cnt + {2'd0, m_axi_arvalid & m_axi_arready} - {2'd0, r_last_hs};
        end
    end

    // ------------------------------------------------------------------ write engine
    localparam [1:0] W_PICK = 2'd0, W_ADDR = 2'd1, W_DATA = 2'd2, W_COOL = 2'd3;
    reg [1:0]     wstate;
    reg [CHW-1:0] wr_ptr;
    reg [4:0]     wbeat;
    reg           wsel_ok;
    reg [CHW-1:0] wsel;
    integer j;
    always @(*) begin
        wsel_ok = 1'b0;
        wsel    = {CHW{1'b0}};
        for (j = N; j >= 1; j = j - 1) begin
            if (wr_elig[(wr_ptr + j) % N]) begin
                wsel_ok = 1'b1;
                wsel    = (wr_ptr + j) % N;
            end
        end
    end

    always @(posedge aclk) begin
        if (!aresetn) begin
            wstate <= W_PICK; m_axi_awvalid <= 1'b0; wr_ptr <= N - 1; b_out <= 4'd0;
        end else begin
            case (wstate)
            W_PICK: if (wsel_ok && b_out < 4'd8) begin
                        aw_ch         <= wsel;
                        aw_blen       <= wr_blen[wsel*5 +: 5];
                        m_axi_awaddr  <= wr_addr_f[wsel*32 +: 32];
                        m_axi_awlen   <= {3'd0, wr_blen[wsel*5 +: 5]} - 8'd1;
                        m_axi_awvalid <= 1'b1;
                        wr_ptr        <= wsel;
                        wbeat         <= 5'd0;
                        wstate        <= W_ADDR;
                    end
            W_ADDR: if (m_axi_awready) begin
                        m_axi_awvalid <= 1'b0;
                        wstate        <= W_DATA;
                    end
            W_DATA: if (w_hs) begin
                        wbeat <= wbeat + 5'd1;
                        if (wbeat == aw_blen - 5'd1) wstate <= W_COOL;
                    end
            default: wstate <= W_PICK;
            endcase
            b_out <= b_out + {3'd0, aw_hs} - {3'd0, m_axi_bvalid};
        end
    end
    assign wr_idle      = (wstate == W_PICK);
    wire [71:0] wsrc    = rxf_dout[aw_ch*72 +: 72];
    assign m_axi_wvalid = (wstate == W_DATA) & rxf_valid[aw_ch];
    assign m_axi_wdata  = wsrc[63:0];
    assign m_axi_wstrb  = wsrc[71:64];
    assign m_axi_wlast  = (wbeat == aw_blen - 5'd1);

    assign set_err = (m_axi_rvalid & m_axi_rresp[1]) | (m_axi_bvalid & m_axi_bresp[1]);
endmodule
