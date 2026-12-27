`timescale 1ns/1ps
`include "uvm_macros.svh"
module tb_linear_vliw;
    import uvm_pkg::*;
    bit clk,rst_n,go,we;
    always #5 clk=~clk;
    logic [143:0] rom[0:2047];
    logic [10:0] addr;
    logic [127:0] data;
    wire [2:0] chip;
    wire [4:0] beat;
    wire valid,done,broken;
    wire [6:0] row;
    wire [31:0][31:0] dots;
    wire [7:0] fire,commit,crc;
    groq_linear32 #(.P_PROGRAM(1)) dut(.clk(clk),.rst_n(rst_n),.go_i(go),.inject_i(1'b0),
        .chip_o(chip),.beat_o(beat),.word_i(data),.valid_o(valid),.done_o(done),
        .bad_o(broken),.row_o(row),.dots_o(dots),.fired_o(fire),.commit_o(commit),.crc_o(crc),
        .imem_we_i(we),.imem_addr_i(addr),.imem_data_i(rom[addr]));
    byte x[16][64],w[32][64];
    int pass_id,rows,issued,retired;
    always_comb for(int j=0;j<16;j++)
        data[8*j+:8]=beat[4] ? x[beat[3:0]][16*chip[1:0]+j] :
                               w[16*chip[2]+j][16*chip[1:0]+beat[3:0]];
    task automatic execute();
        string dir;
        if(!$value$plusargs("DIR=%s",dir)) `uvm_fatal("PATH","missing image directory")
        $readmemh({dir,"/linear.hex"},rom);
        foreach(rom[i]) if($isunknown(rom[i])) `uvm_fatal("ROM","incomplete program")
        if($test$plusargs("DROP_SEND")) rom[8*43]=0;
        repeat(4) @(negedge clk);
        rst_n=1;we=1;
        for(int i=0;i<2048;i++) begin addr=11'(i);@(negedge clk);end
        we=0;
        for(pass_id=0;pass_id<2;pass_id++) begin
            foreach(x[r,k]) x[r][k]=byte'($urandom);
            foreach(w[c,k]) w[c][k]=byte'($urandom);
            for(int k=0;k<64;k++) begin x[0][k]=-128;w[0][k]=-128;w[1][k]=127;end
            go=1;@(negedge clk);go=0;rows=0;
            for(int t=0;t<1200;t++) begin
                if(broken || |crc) `uvm_fatal("TRANSPORT","unexpected timing, routing or integrity error")
                issued+=$countones(fire);
                retired+=$countones(commit);
                if(valid) begin
                    if(row!==7'(rows)) `uvm_fatal("ORDER","wrong row")
                    for(int c=0;c<32;c++) begin
                        int dot;
                        dot=0;
                        for(int k=0;k<64;k++) dot+=int'(x[rows][k])*int'(w[c][k]);
                        if(dots[c]!==dot) `uvm_fatal("DOT",$sformatf("row=%d col=%d got=%h ref=%h",rows,c,dots[c],dot))
                    end
                    rows++;
                end
                if(done) break;
                @(negedge clk);
            end
            if(!done || rows!=16) `uvm_fatal("DRAIN","missing rows")
            @(negedge clk);
        end
        if(issued!=768 || retired!=issued) `uvm_fatal("COUNTS","lost transfers")
    endtask
    class linear_test extends uvm_test;
        `uvm_component_utils(linear_test)
        function new(string name,uvm_component parent);super.new(name,parent);endfunction
        task run_phase(uvm_phase phase);
            phase.raise_objection(this);execute();
            `uvm_info("NEW_UVM_PASS",$sformatf("dots=%0d issue=%0d commit=%0d",pass_id*512,issued,retired),UVM_NONE)
            phase.drop_objection(this);
        endtask
    endclass
    initial run_test();
endmodule
