`timescale 1ns/1ps
module tb_store;
    bit clk,write_i,read_i;
    logic [7:0] tile_i;
    logic [3:0] row_i;
    logic [2:0] shard_i;
    logic [127:0] data_i;
    wire [1023:0] data_o;
    groq_weight_store dut(.*);
    always #10 clk=~clk;
    function automatic logic [127:0] pattern(int k);
        return {32'(k),32'(~k),32'(k*1013904223),32'(k*1664525+17)};
    endfunction
    integer checked;
    initial begin
        checked=0;
        for(int w=0;w<16768;w++) begin
            @(negedge clk);
            write_i=1;tile_i=w/128;shard_i=w/16%8;row_i=w%16;data_i=pattern(w);
        end
        for(int i=0;i<2096;i++) begin
            int idx;
            idx=(i*37)%2096;
            @(negedge clk);
            write_i=0;read_i=1;tile_i=idx/16;row_i=idx%16;
            @(posedge clk);#8;
            for(int s=0;s<8;s++) begin
                if(data_o[128*s+:128]!==pattern((idx/16)*128+s*16+(idx%16)))
                    $fatal(1,"store mismatch tile=%0d row=%0d shard=%0d",tile_i,row_i,s);
                checked++;
            end
        end
        $display("GATE_STORE_PASS words=%0d",checked);
        $finish;
    end
endmodule
