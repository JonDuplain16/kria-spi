`timescale 1ns / 1ps
// Synchronous first-word-fall-through FIFO. Memory has a registered read (infers block
// RAM for large depths, LUT RAM for small ones) followed by an output register, so
// rd_data/rd_valid come straight from flip-flops and back-to-back pops run at one per cycle.
// count = words in memory + output register. The user must never write when count == 2**AW.
module sdma_fifo #(
    parameter integer W  = 64,
    parameter integer AW = 9
) (
    input  wire          clk,
    input  wire          rst,
    input  wire          wr_en,
    input  wire [W-1:0]  wr_data,
    input  wire          rd_en,      // pop (only when rd_valid)
    output reg  [W-1:0]  rd_data,
    output reg           rd_valid,
    output wire [AW:0]   count
);
    reg [W-1:0]  mem [0:(1<<AW)-1];
    reg [AW-1:0] wp, rp;
    reg [AW:0]   mcount;
    wire mem_rd = (mcount != 0) && (!rd_valid || rd_en);

    always @(posedge clk) begin
        if (wr_en)  mem[wp] <= wr_data;
        if (mem_rd) rd_data <= mem[rp];
    end

    always @(posedge clk) begin
        if (rst) begin
            wp <= 0; rp <= 0; mcount <= 0; rd_valid <= 1'b0;
        end else begin
            if (wr_en)  wp <= wp + 1'b1;
            if (mem_rd) rp <= rp + 1'b1;
            mcount <= mcount + {{AW{1'b0}}, wr_en} - {{AW{1'b0}}, mem_rd};
            if (mem_rd)     rd_valid <= 1'b1;
            else if (rd_en) rd_valid <= 1'b0;
        end
    end

    assign count = mcount + {{AW{1'b0}}, rd_valid};
endmodule
