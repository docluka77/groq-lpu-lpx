`timescale 1ns/1ps
// Fill every slot and page. Compare at the issue interface before the
// next active edge. NOP_DELAY is placed just before each page crossing.
module tb_gate_imem;
    bit clk, rst_n, enable_i, we_i;
    bit [17:0] address_i;
    bit [143:0] data_i;
    wire [1151:0] slots_o;
    wire [7:0] valid_o;
    wire [15:0] pc_o, drain_addr_o;
    wire drain_o, halt_o, fault_o;
    always #5 clk = !clk;
    groq_native_imem dut(.*);

    function automatic bit [143:0] pattern(input int row, slot);
        bit [143:0] word;
        bit [31:0] seed;
        seed = 32'ha357c10d ^ (8*row+slot);
        for (int i=0; i<5; i++) begin
            seed ^= (seed << 13);
            seed ^= (seed >> 17);
            seed ^= (seed << 5);
            word = {word[111:0],seed};
        end
        word[139:136] = 4'd0;
        if (row==32767) word[139:136] = 4'd6;
        else if ((row & 2047)==2047) begin
            word[139:136] = 4'd1;
            word[87:72] = 16'd2;
        end
        return word;
    endfunction

    initial begin
        bit [143:0] expected;
        repeat (4) @(negedge clk);
        we_i=1;
        for (int i=0; i<262144; i++) begin
            address_i=18'(i);
            data_i=pattern(i/8,i%8);
            if (i==0 && $test$plusargs("FLIP_WRITE")) data_i[0] ^= 1;
            @(negedge clk);
        end
        we_i=0;
        repeat (2) @(negedge clk);
        rst_n=1;
`ifdef NATIVE_ISSUE_PIPE
        // Explicit SRAM request and return stages. No speculative issue.
        repeat (2) begin
            #1;
            if ({valid_o,pc_o,fault_o,halt_o,drain_o} !== '0) $fatal(1,"fill");
            @(negedge clk);
        end
`endif
        for (int i=0; i<32768; i++) begin
            if ((i & 255)==0) begin
                enable_i=0;
                #1;
                if (pc_o!==16'(i) || valid_o!=='0 || slots_o!=='0) $fatal(1,"stall %0d",i);
                @(negedge clk);
            end
            enable_i=1;
            #1;
            if ({pc_o,valid_o,halt_o,fault_o} !== {16'(i),8'hff,2'b00})
                $fatal(1,"ICU row=%0d pc=%h valid=%h halt=%b fault=%b",i,pc_o,valid_o,halt_o,fault_o);
            for (int j=0; j<8; j++) begin
                expected=pattern(i,j);
                if (slots_o[144*j+:144]!==expected) $fatal(1,"IMEM mismatch row=%0d slot=%0d",i,j);
            end
            if (drain_o!==(expected[135:132]==4'd2) || drain_addr_o!==expected[71:56])
                $fatal(1,"drain %0d",i);
            @(negedge clk);
            if (i!=32767 && (i & 2047)==2047) repeat (2) begin
                if (pc_o!==16'(i) || valid_o!=='0 || fault_o!==0) $fatal(1,"delay %0d",i);
                @(negedge clk);
            end
        end
        if ({halt_o,valid_o,fault_o}!=={1'b1,8'h00,1'b0}) $fatal(1,"HALT");
        $display("IMEM_GATE_PASS rows=32768 slots=262144 delays=15 stalls=128");
        $finish;
    end
endmodule
