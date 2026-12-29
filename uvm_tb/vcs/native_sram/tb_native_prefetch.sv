`timescale 1ns/1ps
// Directed checks for lockstep, prefetch, delay clocks, reset and malformed rows.
module tb_native_prefetch;
    bit clk, rst_n, enable_i, we_i;
    bit [17:0] address_i;
    bit [143:0] data_i;
    wire [1151:0] slots_o;
    wire [7:0] valid_o;
    wire [15:0] pc_o, drain_addr_o;
    wire drain_o, halt_o, fault_o;
    always #5 clk=!clk;
    groq_native_imem dut(.*);
    task automatic load(input int row, slot, op, ticks, payload);
        we_i=1;
        address_i=18'(8*row+slot);
        data_i='0;
        data_i[143:140]=4'(slot);
        data_i[139:136]=4'(op);
        data_i[87:72]=16'(ticks);
        data_i[15:0]=16'(payload);
        @(negedge clk);
    endtask
    task automatic check_cycle(input int pc, input bit en, fire, bad, stop);
        enable_i=en;
        #1;
        if ({pc_o,valid_o,fault_o,halt_o}!=={16'(pc),{8{fire}},bad,stop})
            $fatal(1,"pc=%0d got %d %h fault=%b halt=%b",pc,pc_o,valid_o,fault_o,halt_o);
        if(!fire && slots_o!=='0) $fatal(1,"phantom payload");
        if(fire && slots_o[15:0]!==16'(pc+81)) $fatal(1,"stale fetch");
        @(negedge clk);
    endtask
    task automatic start;
        we_i=0;rst_n=1;
        repeat(2) check_cycle(0,1,0,0,0);
    endtask
    initial begin
        repeat(3) @(negedge clk);
        for(int k=0;k<8;k++) load(0,k,1,2,81);
        load(1,7,6,0,999);
        load(1,0,0,0,82);
        for(int k=0;k<8;k++) load(2,k,1,0,83);
        for(int k=0;k<8;k++) load(3,k,6,0,84);
        start();
        check_cycle(0,1,1,0,0);
        repeat(2) check_cycle(0,0,0,0,0);
        repeat(7) check_cycle(1,0,0,0,0);
        enable_i=1;#1;
        if(slots_o[1151:144]!=='0) $fatal(1,"slot zero clearing");
        check_cycle(1,1,1,0,0);
        check_cycle(2,1,1,0,0);
        check_cycle(3,1,1,0,0);
        repeat(4) check_cycle(3,1,0,0,1);
        rst_n=0;@(negedge clk);
        start();
        check_cycle(0,1,1,0,0);
        rst_n=0;@(negedge clk);
        load(0,4,1,3,81);
        start();
        check_cycle(0,1,0,1,0);
        rst_n=0;@(negedge clk);
        load(0,0,0,0,81);load(0,7,6,0,81);
        start();
        check_cycle(0,1,0,1,0);
        rst_n=0;@(negedge clk);
        for(int k=0;k<8;k++) load(0,k,4,0,81);
        start();
        check_cycle(0,1,0,1,0);
        rst_n=0;@(negedge clk);
        for(int k=0;k<8;k++) load(0,k,1,65535,81);
        start();
        check_cycle(0,1,1,0,0);
        repeat(65535) check_cycle(0,1,0,0,0);
        check_cycle(1,1,1,0,0);
        $display("PREFETCH_PASS reset stall clear delay0 delay2 delay65535 halt bad_op mismatched_op mismatched_delay");
        $finish;
    end
endmodule
