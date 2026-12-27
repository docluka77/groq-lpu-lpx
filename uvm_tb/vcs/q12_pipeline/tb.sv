`timescale 1ns/1ps
`include "uvm_macros.svh"
module tb_q12;
    import uvm_pkg::*;
    bit clk,rst_n,valid,mask;
    always #5 clk=~clk;
    logic [63:0] n,rad,gap;
    logic [31:0] d,a,b,c,e;
    logic [3:0] op;
    wire vr,vd,vx,vl,bad,zero;
    wire [31:0] root,q;
    wire [63:0] result;
    wire [8:0] idx;
    groq_q12_root r0(clk,rst_n,valid,rad,vr,root);
    groq_q12_div d0(clk,rst_n,valid,n,d,vd,bad,q);
    wire [8:0] unused_lookup;
    wire unused_lookup_v;
    groq_q12_exp e0(clk,rst_n,valid,mask,gap,64'd0,vx,zero,idx,unused_lookup,unused_lookup_v);
    groq_vxm_q12_lane l0(clk,rst_n,valid,op,a,b,c,e,vl,result);
    logic [63:0] vectors[0:4095][0:16];
    int checked,faults;
    task automatic check_stream();
        string dir;
        int f;
        if(!$value$plusargs("DIR=%s",dir)) `uvm_fatal("DIR","missing vectors")
        f=$fopen({dir,"/pipeline.txt"},"r");
        foreach(vectors[i,j])
            if($fscanf(f,"%h",vectors[i][j])!=1) `uvm_fatal("FILE","short vector")
        $fclose(f);
        repeat(4) @(negedge clk);
        rst_n=1;
        for(int t=0;t<=4104;t++) begin
            int k;
            k=t-2;
            if({vx,vl}!=={2{k>=0 && k<4096 && vectors[k][0][0]}}) `uvm_fatal("SHORT","valid misalignment")
            if(vx && (zero!==vectors[k][10][0] || (!zero && idx!==vectors[k][9][8:0]) ||
                      result!==vectors[k][16])) `uvm_fatal("ARITH",$sformatf("case %d",k))
            k=t-8;
            if({vr,vd}!=={2{k>=0 && k<4096 && vectors[k][0][0]}}) `uvm_fatal("LONG","valid misalignment")
            if(vr) begin
                checked++;
                if(bad) faults++;
                if(root!==vectors[k][6][31:0] || bad!==vectors[k][4][0] ||
                   (!bad && q!==vectors[k][3][31:0])) `uvm_fatal("DIVROOT",$sformatf("case %d",k))
            end
            valid=0;
            if(t<4096) begin
                valid=vectors[t][0][0];n=vectors[t][1];d=vectors[t][2][31:0];rad=vectors[t][5];
                gap=vectors[t][7];mask=vectors[t][8][0];op=vectors[t][11][3:0];
                a=vectors[t][12][31:0];b=vectors[t][13][31:0];c=vectors[t][14][31:0];e=vectors[t][15][31:0];
            end
            @(negedge clk);
        end
        if(checked<3000 || !faults) `uvm_fatal("COUNT","insufficient vectors")
    endtask
    class q12_test extends uvm_test;
        `uvm_component_utils(q12_test)
        function new(string name,uvm_component parent);super.new(name,parent);endfunction
        task run_phase(uvm_phase phase);
            phase.raise_objection(this);check_stream();
            `uvm_info("NEW_UVM_PASS",$sformatf("accepted=%0d exception_flags=%0d",checked,faults),UVM_NONE)
            phase.drop_objection(this);
        endtask
    endclass
    initial run_test();
endmodule
