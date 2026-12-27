`timescale 1ns/1ps
`include "uvm_macros.svh"
module tb_full_vliw;
    import uvm_pkg::*;
    bit clk,rst_n,cfg,start,take;
    always #5 clk=~clk;
    logic [1:0] space_id;
    logic [14:0] addr;
    logic [143:0] word;
    logic [15:0][8:0] tokens;
    wire idle,valid,error;
    wire [3:0] row,chunk,stage;
    wire [2:0] layer;
    wire [7:0] fire,commit,crc;
    wire [127:0] data;
    groq_vliw_layer dut(.clk(clk),.rst_n(rst_n),.cfg_valid_i(cfg),.cfg_space_i(space_id),
        .cfg_addr_i(addr),.cfg_data_i(word),.start_i(start),.tokens_i(tokens),
        .idle_o(idle),.valid_o(valid),.error_o(error),.ready_i(take),.token_o(row),
        .word_o(chunk),.stage_o(stage),.layer_o(layer),.data_o(data),
        .issue_o(fire),.commit_o(commit),.crc_o(crc));
    string dir;
    int trace_fd,issued,retired,cycles,stalls,outputs,heads,markers,commands,tiles;
    task automatic load(input string name,input int bank,input int count);
        int f;
        logic [143:0] tmp;
        f=$fopen({dir,"/",name,".hex"},"r");
        if(!f) `uvm_fatal("INPUT",name)
        space_id=2'(bank);cfg=1;
        for(int i=0;i<count;i++) begin
            if(!idle || $fscanf(f,"%h",tmp)!=1 || $isunknown(tmp)) `uvm_fatal("LOAD",name)
            // Delete the EXP command, leaving a context request without weights.
            if(bank==2 && $test$plusargs("NO_EXP") && tmp[31:16]==9) tmp[31:16]=10;
            addr=15'(i);word=tmp;@(negedge clk);
        end
        if($fscanf(f,"%h",tmp)==1) `uvm_fatal("EXTRA",name)
        cfg=0;$fclose(f);
    endtask
    // Sample after NBA. No reference tensor or expected scores enter simulation.
    task automatic dump_stage(input int first,last);
        int n;
        if(layer!==3'(markers/12) || stage!==4'(markers%12+1))
            `uvm_fatal("MARK","out-of-order layer/stage")
        markers++;
        case(stage)
            2,3:n=128;
            9:n=344;
            10:n=172;
            default:n=64;
        endcase
        for(int r=first;r<last;r++) begin
            $fwrite(trace_fd,"%0d %0d %0d 0",layer,stage,r);
            for(int j=0;j<n;j++) begin
                logic signed [31:0] val;
                case(stage)
                    1,5,6,8,10:val=dut.a[r][j];
                    2,3:val=dut.qkv[r][j];
                    4:val=dut.kv[layer][r][j];
                    7,12:val=dut.x[r][j];
                    9:val=dut.ff[r][j];
                    11:val=dut.down[r][j];
                    default:val='x;
                endcase
                if($isunknown(val)) `uvm_fatal("UNKNOWN","undefined stage")
                $fwrite(trace_fd," %0d",val);
            end
            $fwrite(trace_fd,"\n");
        end
    endtask
    task automatic run_image(input string name,input int count,first,last);
        int seen,words;
        bit held,expect_reject;
        logic [135:0] saved;
        load(name,2,count);
        markers=0;seen=0;words=0;held=0;
        start=1;@(negedge clk);start=0;
        tokens='1;
        while(!idle) begin
            if(error!==0) begin
                if($test$plusargs("COLD_APPEND") && dut.err===1 && dut.pc==1 && issued==0)
                    `uvm_fatal("KV_HISTORY","rejected missing prefix before first projection")
                if(expect_reject && dut.err===1 && dut.op==dut.MIX && !dut.broken &&
                   issued==4*48*8 && dut.att_phase==0)
                    `uvm_fatal("NO_DENOM","MIX without exponential reduction rejected")
                `uvm_fatal("DEVICE",$sformatf("pc=%0d op=%d layer=%0d state=%d",dut.pc,dut.op,layer,dut.state))
            end
            if(expect_reject) `uvm_fatal("ACCEPTED","missing EXP did not fault on dispatch")
            cycles++;
            if(cycles>220000) `uvm_fatal("WATCHDOG","no progress")
            if(dut.state==dut.EXECUTE) begin
                if(dut.pc!==12'(seen)) `uvm_fatal("PC","instruction skipped or replayed")
                seen++;commands++;
                if(dut.op==dut.TILE) tiles++;
                if(dut.op==dut.MIX && $test$plusargs("NO_EXP") && dut.att_phase===1) begin
                    // The deliberately malformed MIX must reach the DUT. Check its
                    // sticky error at the very next negative edge before tracing.
                    expect_reject=1;
                end else if(dut.op==dut.MIX) begin
                    if(dut.att_phase!==2 || dut.den<=0) `uvm_fatal("SOFTMAX","invalid divisor")
                    $fwrite(trace_fd,"%0d 13 %0d %0d %0d",dut.layer,dut.r,dut.head,dut.den);
                    for(int t=0;t<16;t++) $fwrite(trace_fd," %0d",dut.scores[t]);
                    for(int t=0;t<16;t++) $fwrite(trace_fd," %0d",dut.factor[t]);
                    $fwrite(trace_fd,"\n");
                    heads++;
                end
            end
            issued+=$countones(fire);retired+=$countones(commit);
            if(stage!=0) dump_stage(first,last);
            if(held && (!valid || saved!=={row,chunk,data})) `uvm_fatal("HOLD","output changed during stall")
            take=(cycles%5!=0);
            held=valid && !take;
            if(held) begin saved={row,chunk,data};stalls++;end
            if(valid && take) begin
                if(row!==4'(first+words/16) || chunk!==4'(words%16) || $isunknown(data))
                    `uvm_fatal("OUT","output ordering or data")
                $fwrite(trace_fd,"4 14 %0d %0d",row,chunk);
                for(int j=0;j<4;j++) $fwrite(trace_fd," %0d",$signed(data[j*32+:32]));
                $fwrite(trace_fd,"\n");
                words++;outputs++;
            end
            @(negedge clk);
        end
        if(held || words!=16*(last-first) || markers!=60 || seen!=count)
            `uvm_fatal("TOTAL","lost output, marker or instruction")
        $fflush(trace_fd);
    endtask
    task automatic execute();
        int passes;
        logic [8:0] ids[0:15];
        if(!$value$plusargs("DIR=%s",dir)) `uvm_fatal("PATH","missing images")
        $readmemh({dir,"/tokens.hex"},ids);
        for(int i=0;i<16;i++) tokens[i]=ids[i];
        trace_fd=$fopen("trace.txt","w");
        if(!trace_fd) `uvm_fatal("TRACE","cannot open trace")
        repeat(4) @(negedge clk);rst_n=1;@(negedge clk);
        load("parameters",0,25437);
        load("linear",1,2048);
        passes=1;
        if($test$plusargs("SPLIT")) begin
            passes=2;
            tokens[15]='1;
            run_image("prefix",2757,0,15);
            // Only the new token is valid. Do not reload weights or any state.
            tokens='1;tokens[15]=ids[15];
            run_image("append",293,15,16);
        end else if($test$plusargs("COLD_APPEND")) run_image("append",293,15,16);
        else run_image("full",2933,0,16);
        $fclose(trace_fd);
        if(issued!=passes*44160 || retired!=issued || outputs!=256 || heads!=640 ||
           tiles!=passes*115 || !stalls) `uvm_fatal("COUNT","inconsistent retirement")
    endtask
    class full_test extends uvm_test;
        `uvm_component_utils(full_test)
        function new(string name,uvm_component parent);super.new(name,parent);endfunction
        task run_phase(uvm_phase phase);
            phase.raise_objection(this);execute();
            `uvm_info("NEW_UVM_PASS",$sformatf("commands=%0d tiles=%0d heads=%0d issue=%0d commit=%0d words=%0d stalls=%0d busy=%0d",commands,tiles,heads,issued,retired,outputs,stalls,cycles),UVM_NONE)
            phase.drop_objection(this);
        endtask
    endclass
    initial run_test();
endmodule
