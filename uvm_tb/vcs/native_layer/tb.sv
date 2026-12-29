`timescale 1ns/1ps
`include "uvm_macros.svh"
module tb_native_layer;
    import uvm_pkg::*;
    bit clk,rst_n,cfg,start,take;
    always #5 clk=~clk;
    logic [1:0] space_id;
    logic [17:0] addr;
    logic [143:0] word;
    logic [15:0][8:0] tokens;
    wire idle,valid,error;
    wire [3:0] row,chunk,stage;
    wire [2:0] layer;
    wire [15:0] pc,annotation;
    assign stage=annotation[3:0];
    assign layer=annotation[10:8];
    logic signed [31:0] saved_kv[5][16][64];
    int reads,writes;

    wire [7:0] fire,commit,crc;
    wire [127:0] data;
    groq_native_cluster dut(.clk(clk),.rst_n(rst_n),.cfg_valid_i(cfg),.cfg_space_i(space_id),
        .cfg_addr_i(addr),.cfg_data_i(word),.start_i(start),.tokens_i(tokens),
        .idle_o(idle),.valid_o(valid),.error_o(error),.ready_i(take),.token_o(row),
        .word_o(chunk),.pc_o(pc),.trace_o(annotation),.data_o(data),
        .issue_o(fire),.commit_o(commit),.crc_o(crc));
    // Passive hierarchical probes. The RTL contains no mirror storage.
    wire [2047:0] x_view[16];
    for(genvar g=0;g<4;g++) begin : view_x
        for(genvar t=0;t<16;t++) assign x_view[t][g*512+:512]=dut.x_rows[g].block_rf.rows[t];
    end
    wire [4095:0] qkv_view[16];
    for(genvar g=0;g<8;g++) begin : view_qkv
        for(genvar t=0;t<16;t++) assign qkv_view[t][g*512+:512]=dut.qkv_rows[g].block_rf.rows[t];
    end
    wire [11263:0] ff_view[16];
    for(genvar g=0;g<22;g++) begin : view_ff
        for(genvar t=0;t<16;t++) assign ff_view[t][g*512+:512]=dut.ff_rows[g].block_rf.rows[t];
    end
    wire [6143:0] a_view[16];
    for(genvar g=0;g<12;g++) begin : view_a
        for(genvar t=0;t<16;t++) assign a_view[t][g*512+:512]=dut.a_rows[g].block_rf.rows[t];
    end
    wire [2047:0] down_view[16];
    for(genvar g=0;g<4;g++) begin : view_down
        for(genvar t=0;t<16;t++) assign down_view[t][g*512+:512]=dut.down_rows[g].block_rf.rows[t];
    end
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
            addr=18'(i);word=tmp;@(negedge clk);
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
                    1,5,6,8,10:val=a_view[r][j*32+:32];
                    2,3:val=qkv_view[r][j*32+:32];
                    4:val=saved_kv[layer][r][j];
                    7,12:val=x_view[r][j*32+:32];
                    9:val=ff_view[r][j*32+:32];
                    11:val=down_view[r][j*32+:32];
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
        int f,rc;
        logic [17:0] index;
        logic [143:0] instruction;
        f=$fopen({dir,"/",name,".hex"},"r");
        if(!f) `uvm_fatal("PROGRAM","cannot read native image")
        space_id=2;cfg=1;
        while(!$feof(f)) begin
            rc=$fscanf(f,"%h %h",index,instruction);
            if(rc==-1) break;
            if(rc!=2 || !idle || $isunknown({index,instruction})) `uvm_fatal("IMAGE","invalid IMEM record")
            addr=index;word=instruction;
            // Replace only the VXM slot, leaving the scheduled MEM/SXM traffic intact.
            if($test$plusargs("NO_EXP") && index[2:0]==3 && word[127:124]==7) word[127:124]='0;
            @(negedge clk);
        end
        $fclose(f);cfg=0;
        markers=0;seen=0;words=0;held=0;
        start=1;@(negedge clk);start=0;
        tokens='1;
        while(!idle) begin
            if(error!==0) begin
                if($test$plusargs("COLD_APPEND") && dut.err===1 && pc==1 && issued==0)
                    `uvm_fatal("KV_HISTORY","cold append rejected")
                if(expect_reject && dut.err===1 && !dut.broken && issued==4*48*8)
                    `uvm_fatal("NO_DENOM","missing mass rejected by hardware")
                `uvm_fatal("DEVICE",$sformatf("pc=%0d rd=%d vx=%d wr=%d",pc,dut.rd_op,dut.vx_op,dut.wr_op))
            end
            if(expect_reject) `uvm_fatal("ACCEPTED","missing mass did not fault")
            cycles++;
            if(cycles>330000) `uvm_fatal("WATCHDOG","no progress")
            take=(cycles%5!=0);
            #1;
            if(&dut.fire) begin
                if(pc!==16'(seen)) `uvm_fatal("PC",$sformatf("pc=%0d expected=%0d",pc,seen))
                seen++;commands++;
            end
            if(dut.launch) tiles++;
            if(dut.store_kv) begin
                for(int j=0;j<8;j++) begin
                    saved_kv[dut.layer][dut.r][8*dut.idx+j]=dut.kv_in[32*j+:32];
                    saved_kv[dut.layer][dut.r][32+8*dut.idx+j]=dut.kv_in[256+32*j+:32];
                end
                writes++;
            end
            if(dut.kv_valid) begin
                for(int j=0;j<8;j++) begin
                    int k;
                    k=8*(dut.tag[1].head/2)+j;
                    if(dut.kv_out[32*j+:32]!==saved_kv[dut.tag[1].dest.layer][dut.tag[1].dest.vec][k] ||
                       dut.kv_out[256+32*j+:32]!==saved_kv[dut.tag[1].dest.layer][dut.tag[1].dest.vec][32+k])
                        `uvm_fatal("SECDED","read did not match observed KV write")
                end
                reads++;
            end
            if(dut.vector_issue && dut.src.file_id==11 && dut.idx==0) begin
                if($test$plusargs("NO_EXP") && dut.missing_mass) expect_reject=1;
                else begin
                    if(!dut.mass_ready || dut.den==0) `uvm_fatal("SOFTMAX","invalid mass")
                    $fwrite(trace_fd,"%0d 13 %0d %0d %0d",dut.layer,dut.r,dut.h,dut.den);
                    for(int t=0;t<16;t++) $fwrite(trace_fd," %0d",dut.scores[t]);
                    for(int t=0;t<16;t++) $fwrite(trace_fd," %0d",dut.factor[t]);
                    $fwrite(trace_fd,"\n");
                    heads++;
                end
            end
            issued+=$countones(fire);retired+=$countones(commit);
            if(stage!=0) dump_stage(first,last);
            if(held && (!valid || saved!=={row,chunk,data})) `uvm_fatal("HOLD","output changed during stall")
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
        load("banked",0,25601);
        load("linear",1,2048);
        passes=1;
        if($test$plusargs("SPLIT")) begin
            passes=2;
            tokens[15]='1;
            run_image("prefix",17502,0,15);
            // Only the new token is valid. Do not reload weights or any state.
            tokens='1;tokens[15]=ids[15];
            run_image("append",1652,15,16);
        end else if($test$plusargs("COLD_APPEND")) run_image("append",1652,15,16);
        else run_image("full",18977,0,16);
        $fclose(trace_fd);
        if(issued!=passes*44160 || retired!=issued || outputs!=256 || heads!=640 ||
           writes!=320 || reads!=5440 || tiles!=passes*115 || !stalls) `uvm_fatal("COUNT","inconsistent retirement")
    endtask
    class full_test extends uvm_test;
        `uvm_component_utils(full_test)
        function new(string name,uvm_component parent);super.new(name,parent);endfunction
        task run_phase(uvm_phase phase);
            phase.raise_objection(this);execute();
            `uvm_info("NEW_UVM_PASS",$sformatf("commands=%0d tiles=%0d heads=%0d issue=%0d commit=%0d words=%0d stalls=%0d busy=%0d kv_reads=%0d kv_writes=%0d",commands,tiles,heads,issued,retired,outputs,stalls,cycles,reads,writes),UVM_NONE)
            phase.drop_objection(this);
        endtask
    endclass
    initial run_test();
endmodule
