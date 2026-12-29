`timescale 1ns/1ps
module tb_native_rows;
    bit clk;
    bit [3:0] rd_i, wr_i;
    bit [15:0] mask_i;
    bit [511:0] data_i;
    wire [511:0] data_o;
    bit [511:0] reference [0:15];
    int checked;
    groq_native_rows dut(.*);
    always #5 clk = ~clk;

    task automatic cycle(input int row, read_row, step, input bit [15:0] mask);
        @(negedge clk);
        rd_i = 4'(read_row);
        wr_i = 4'(row);
        mask_i = mask;
        for (int j=0; j<16; j++)
            data_i[32*j+:32] = (step+1)*32'h9372cb35 ^ (j+77)*32'h79ff1237 ^ row;
        for (int j=0; j<16; j++)
            if (mask[j]) reference[wr_i][32*j+:32] = data_i[32*j+:32];
        if (step==0 && $test$plusargs("FLIP_WRITE")) data_i[0] ^= 1;
        @(posedge clk);
        #1;
        if (data_o !== reference[rd_i]) $fatal(1,"ROW_MISMATCH step=%0d row=%0d",step,rd_i);
        checked++;
    endtask

    initial begin
        for (int row=0; row<16; row++) cycle(row,row,row,'1);
        for (int i=0; i<256; i++)
            cycle(i/16,i/16,16+i,16'b1 << (i%16));
        for (int i=0; i<256; i++)
            cycle(i/16,i%16,272+i,16'((i+17)*32'h3fea819d));
        for (int row=0; row<16; row++) cycle(row,row,528+row,'0);
        if (checked!=544) $fatal(1,"wrong test count");
        $display("ROWS_PASS checks=544 bits=278528");
        $finish;
    end
endmodule
