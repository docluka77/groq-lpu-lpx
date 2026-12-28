`timescale 1ns/1ps
// A 512-bit KV row is split across four SECDED slices. Walk every
// physical address, including the three unused layer codes.
module tb_gate_kv;
    bit clk, rst_n, write_i, read_i;
    bit [8:0] address;
    bit [511:0] data_i;
    wire [511:0] data_o;
    wire valid_o, fault_o;
    always #5 clk = !clk;
    groq_native_kv dut(.layer_i(address[8:6]), .pos_i(address[5:2]),
                       .group_i(address[1:0]), .*);

    function automatic bit [511:0] pattern(input int pass, addr);
        bit [511:0] value;
        bit [31:0] state;
        value = '0;
        value[addr] = 1'b1;
        if (pass == 0) return value;
        if (pass == 1) return ~value;
        state = 32'h628ea4d1 ^ addr;
        for (int i=0; i<16; i++) begin
            state ^= (state << 13);
            state ^= (state >> 17);
            state ^= (state << 5);
            value[32*i+:32] = state;
        end
        return value;
    endfunction

    initial begin
        repeat (4) @(negedge clk);
        rst_n = 1;
        repeat (6) @(negedge clk);
        for (int pass=0; pass<3; pass++) begin
            write_i = 1;
            for (int i=0; i<512; i++) begin
                address = 9'(i);
                data_i = pattern(pass, i);
                if (pass==0 && i==0 && $test$plusargs("FLIP_WRITE")) data_i[0] ^= 1;
                @(negedge clk);
                if ({valid_o,fault_o} !== 2'b00) $fatal(1, "KV write status %0d",i);
            end
            write_i = 0;
            read_i = 1;
            for (int i=0; i<512; i++) begin
                address = 9'(i*173);
                @(negedge clk);
                if ({valid_o,fault_o} !== 2'b10 || data_o !== pattern(pass,int'(address)))
                    $fatal(1, "KV mismatch pass=%0d addr=%0d status=%b%b data=%h",pass,address,valid_o,fault_o,data_o);
            end
            read_i = 0;
        end
        $display("KV_GATE_PASS rows=512 writes=1536 reads=1536 bits=786432");
        $finish;
    end
endmodule
