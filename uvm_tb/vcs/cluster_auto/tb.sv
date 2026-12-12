`timescale 1ns/1ps
`include "uvm_macros.svh"
interface auto_if(input logic clk);
    logic rst_n,iv,ir,ov,orr,err;
    logic [127:0] din,dout;
    logic [2:0] stream_id;
    logic [3:0] pos;
    wire [4:0] stage;
    wire launch,pv,pa;
    wire [127:0] pdata;
    wire [7:0] issue,commit,resp;
    wire [7:0][31:0] tag;
    wire [7:0][2:0] origin;
    wire [7:0][127:0] result;
endinterface
package auto_pkg;
    import uvm_pkg::*;
    class auto_test extends uvm_test;
        `uvm_component_utils(auto_test)
        virtual auto_if v;
        bit [127:0] gold[21][8][16];
        function new(string name,uvm_component parent); super.new(name,parent);endfunction
        task batch(string file_name,int seed);
            int fd, cycle, first, inputs, outputs, due_post, rows, blocked, previous;
            int seen[21][8];
            int due[int];
            bit held, offering;
            logic [134:0] saved;
            fd=$fopen(file_name,"r");
            if(!fd) `uvm_fatal("FILE","missing fixture")
            for(int s=0;s<8;s++) for(int a=0;a<21;a++) for(int r=0;r<16;r++)
                if($fscanf(fd,"%h",gold[a][s][r])!=1) `uvm_fatal("FILE","short fixture")
            $fclose(fd);
            due_post=-1;
            previous=7;
            for(cycle=0;cycle<50000;cycle++) begin
                int st,s,r;
                bit [7:0] want_commit,want_rx;
                if(!offering && inputs<896) offering=$urandom_range(3)!=0;
                v.iv=offering;
                if(offering) v.din=gold[(inputs/16)%7][inputs/112][inputs%16];
                v.orr=(cycle%991>=135 && $urandom_range(3)!=0);
                @(posedge v.clk);
                if(v.err!==0 || $isunknown({v.ir,v.ov,v.stage,v.launch,v.pv,v.pa,v.issue,v.commit,v.resp}))
                    `uvm_fatal("AUTO_STATUS",$sformatf("cycle=%0d stage=%0d",cycle,v.stage))
                st=v.stage;
                if(v.iv && v.ir) begin
                    if(inputs==0) first=cycle;
                    inputs++;offering=0;
                end
                if(inputs<896 && (v.launch || |v.issue || v.ov)) `uvm_fatal("AUTO_EARLY","incomplete input frame")
                if(st!=previous) begin
                    if(st!=previous+1) `uvm_fatal("AUTO_SEQ","stage skipped")
                    for(int i=0;i<8;i++)
                        if(seen[previous][i]!=16) `uvm_fatal("AUTO_DROP","stage changed before drain")
                    previous=st;
                end
                if(v.launch) begin
                    if(due_post>=0) `uvm_fatal("AUTO_POST","overlapping vectors")
                    case(st)
                        7,16: due_post=cycle+43;
                        12: due_post=cycle+49;
                        15,18,20: due_post=cycle+17;
                        default: `uvm_fatal("AUTO_OP","wrong vector stage")
                    endcase
                end
                if(v.pv!==(due_post>=0 && cycle>=due_post)) `uvm_fatal("AUTO_LATENCY","vector valid timing")
                if(v.pv) begin
                    s=v.stream_id;r=v.pos;
                    if($isunknown({v.stream_id,v.pos}) || r!=seen[st][s] || v.pdata!==gold[st][s][r])
                        `uvm_fatal("AUTO_POST_BITS",$sformatf("stage=%0d stream=%0d row=%0d",st,s,r))
                    if(v.pa) begin seen[st][s]++;rows++;due_post=-1;end
                end
                if(|v.issue) begin
                    if(v.issue!==8'hff || !(st inside {8,9,10,11,13,14,17,19}))
                        `uvm_fatal("AUTO_ISSUE","matrix issue mask or stage")
                    due[cycle+26]=st;
                end
                want_commit=due.exists(cycle)?8'hff:0;
                want_rx=due.exists(cycle-1)?8'hff:0;
                if(v.commit!==want_commit || v.resp!==want_rx)
                    `uvm_fatal("AUTO_MATRIX_TIME","matrix commit or retirement")
                for(int d=0;d<8;d++) if(v.resp[d]) begin
                    logic [127:0] observed;
                    s=(d+7)%8;r=seen[st][s];
                    observed=v.result[d];
                    if($test$plusargs("BAD_READBACK") && st==11 && s==7 && r==15) observed[0]^=1;
                    if(due[cycle-1]!=st || v.origin[d]!==3'(s) || r>=16 ||
                       v.tag[d]!==((st<<16)+(s<<8)+r) || observed!==gold[st][s][r])
                        `uvm_fatal("AUTO_BITS",$sformatf("stage=%0d stream=%0d row=%0d port=%0d",st,s,r,d))
                    seen[st][s]++;rows++;
                end
                if(v.ov!==(st==20 && v.pv)) `uvm_fatal("AUTO_VALID","external valid")
                if(held && (!v.ov || {v.stream_id,v.pos,v.dout}!==saved))
                    `uvm_fatal("AUTO_HOLD","data or destination changed under stall")
                held=v.ov && !v.orr;
                saved={v.stream_id,v.pos,v.dout};
                if(held) blocked++;
                if(v.ov && v.orr) begin
                    if(v.stream_id!==3'(outputs/16) || v.pos!==4'(outputs%16) ||
                       v.dout!==gold[20][outputs/16][outputs%16])
                        `uvm_fatal("AUTO_OUTPUT","bad final result")
                    outputs++;
                end
                @(negedge v.clk);
                if(outputs==128) break;
            end
            if(outputs!=128 || inputs!=896 || !blocked || rows!=1792)
                `uvm_fatal("AUTO_COUNT",$sformatf("stage=%0d inputs=%0d outputs=%0d rows=%0d",v.stage,inputs,outputs,rows))
            `uvm_info("AUTO_STATS",$sformatf("seed=%0d inputs=%0d outputs=%0d checked=%0d lanes=%0d stalls=%0d cycles=%0d",
                       seed,inputs,outputs,rows,rows*16,blocked,cycle-first+1),UVM_NONE)
        endtask
        task run_phase(uvm_phase phase);
            string dir;
            phase.raise_objection(this);
            if(!uvm_config_db#(virtual auto_if)::get(this,"","vif",v) || !$value$plusargs("DIR=%s",dir))
                `uvm_fatal("CFG","missing directory or interface")
            v.rst_n=0;v.iv=0;v.orr=0;v.din=0;
            repeat(6) @(negedge v.clk);v.rst_n=1;
            batch({dir,"/block88101.hex"},88101);
            // ADVANCE still carries stage 20 for exactly one clock.
            v.iv=0;
            @(posedge v.clk);
            if(v.stage!==5'd20 || {v.ir,v.err,v.ov,v.resp,v.commit,v.pv}!==0)
                `uvm_fatal("AUTO_BOUNDARY","bad final drain")
            @(negedge v.clk);
            if(v.stage!==5'd7 || v.ir!==1) `uvm_fatal("AUTO_RELOAD","missed next frame")
            batch({dir,"/block88102.hex"},88102);
            v.iv=0;v.orr=1;
            repeat(64) begin
                @(posedge v.clk);
                if({v.ov,v.err,v.resp,v.commit,v.pv}!==0) `uvm_fatal("AUTO_DRAIN","spurious retirement")
            end
            if(v.ir!==1) `uvm_fatal("AUTO_REARM","not ready for next batch")
            `uvm_info("NEW_UVM_PASS","two autonomous batches, one reset, 57344 lanes and 524288 MACs",UVM_NONE)
            phase.drop_objection(this);
        endtask
    endclass
endpackage
module tb_auto;
    import uvm_pkg::*;import auto_pkg::*;
    bit clk;always #5 clk=~clk;
    auto_if v(clk);
    groq_causal_block dut(.clk(clk),.rst_n(v.rst_n),.in_valid_i(v.iv),.in_ready_o(v.ir),
        .in_data_i(v.din),.out_ready_i(v.orr),.out_valid_o(v.ov),.out_data_o(v.dout),
        .out_stream_o(v.stream_id),.out_position_o(v.pos),.fatal_o(v.err));
    assign v.stage=dut.stage;
    assign v.launch=dut.post.valid_i && dut.post_ready;
    assign v.pv=dut.post_valid;
    assign v.pa=dut.post_accept;
    assign v.pdata=dut.pdata;
    assign v.issue=dut.issue & dut.grant;
    assign v.commit=dut.commit;
    assign v.resp=dut.resp;
    assign v.tag=dut.returned;
    assign v.origin=dut.origin;
    assign v.result=dut.result;
    initial begin
        uvm_config_db#(virtual auto_if)::set(null,"*","vif",v);
        run_test();
    end
    initial #2000000 $fatal(1,"timeout");
endmodule
