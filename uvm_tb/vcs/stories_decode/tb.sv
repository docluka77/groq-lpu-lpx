`timescale 1ns/1ps
`include "uvm_macros.svh"
module tb_decode;
    import uvm_pkg::*;
`ifdef NETWORK_DECODE
    localparam bit NETWORK=1;
`else
    localparam bit NETWORK=0;
`endif
    bit clk,rst_n,load,take;
    always #5 clk=~clk;
    bit [1:0] req,fresh,feedback;
    logic [1:0][8:0] token;
    logic [14:0] addr;
    logic [127:0] image;
    wire [1:0] grant;
    wire valid,owner,error;
    wire [8:0] pos,best;
    wire [3:0] blk,stage;
    wire [2:0] layer;
    wire [1023:0] logits;
    wire [7:0] fire,commit,crc;
    groq_story_decode #(.CLUSTER(NETWORK)) dut(.clk(clk),.rst_n(rst_n),.load_i(load),
        .address_i(addr),.image_i(image),.request_i(req),.restart_i(fresh),.feedback_i(feedback),
        .token_i(token),.grant_o(grant),.valid_o(valid),.owner_o(owner),.error_o(error),
        .ready_i(take),.position_o(pos),.best_o(best),.block_o(blk),.stage_o(stage),
        .layer_o(layer),.logits_o(logits),.fire_o(fire),.commit_o(commit),.crc_o(crc));
    int fd[2],src[2],n[2],limit,cyc,accepted,retired,steps,words,stalls,checks,issued,received,retries;
    int u,p,turn,pauses,kv_count,scans;
    bit active,held;
    logic [1037:0] saved;
    logic [31:0] expected_kv[64];
    bit due[int],flips[int];
    string dir;
    function automatic logic [31:0] observe(int s,i);
        case(s)
            1,4,6,8,10:return dut.a[i];
            2,3:return dut.qkv[i];
            5,9:return dut.x[i];
            7:return dut.ff[i];
            default:return 'x;
        endcase
    endfunction
    task automatic inspect();
        int width;
        logic [31:0] expect_bits;
        if(steps>=46 || stage!==(steps==45?10:1+steps%9) || layer!==3'(steps/9+(stage==9)))
            `uvm_fatal("DECODE_ORDER",$sformatf("step=%d layer=%d stage=%d",steps,layer,stage))
        case(stage)
            2,3:width=128;
            7:width=344;
            8:width=172;
            default:width=64;
        endcase
        for(int i=0;i<width;i++) begin
            if($fscanf(fd[u],"%h",expect_bits)!=1) `uvm_fatal("DECODE_FILE","short stage")
            if($test$plusargs("MUTATE") && u==1 && p==3 && steps==39 && i==37) expect_bits[11]^=1;
            if(observe(stage,i)!==expect_bits)
                `uvm_fatal("DECODE_BITS",$sformatf("user=%0d pos=%0d step=%0d i=%0d got=%h expected=%h",u,p,steps,i,observe(stage,i),expect_bits))
            if(stage==3 && i>=64) expected_kv[i-64]=expect_bits;
            checks++;
        end
        steps++;
    endtask
    always @(posedge clk) if(rst_n) begin
        cyc++;
        if(error!==0 || $isunknown({grant,valid,stage,fire,commit,crc}) || cyc>(NETWORK?24000000:2400000))
            `uvm_fatal("DECODE_STATUS",$sformatf("cycle=%d error=%b",cyc,error))
        if(commit!==(due.exists(cyc)?8'hff:0) || crc!==(flips.exists(cyc)?8'hff:0))
            `uvm_fatal("DECODE_LINK","bad commit or replay cycle")
        if(|fire) begin
            if(fire!==255) `uvm_fatal("DECODE_LINK","partial grant")
            due[cyc+26]=1;
            if(issued%48==13) flips[cyc+12]=1;
            issued++;
        end
        if(|commit) received++;
        if(|crc) retries++;
        if(active) begin
            if(grant || owner!==1'(u) || pos!==9'(p) || dut.token!==9'(src[u]))
                `uvm_fatal("DECODE_OWNER","wrong owner, position or feedback token")
            if(stage) inspect();
            if(dut.state==dut.MAXIMUM || dut.state==dut.ACCUM) begin
                if(dut.start_row!==13'(u*2560+layer*512) || dut.scan!==9'(scans%(p+1)))
                    `uvm_fatal("DECODE_SCAN","incorrect history address")
                if(dut.state==dut.MAXIMUM && dut.scan==0) begin
                    for(int k=0;k<64;k++) if(dut.kv[u*2560+layer*512+p][k]!==expected_kv[k])
                        `uvm_fatal("DECODE_KV","bad new entry")
                    kv_count++;
                end
                scans++;
            end
        end
        if(|grant) begin
            u=req[turn]?turn:1-turn;
            if(grant!==(1<<u) || active || !req[u]) `uvm_fatal("DECODE_RR","bad grant")
            p=n[u];turn=1-u;accepted++;active=1;steps=0;words=0;scans=0;
        end
        if(held && (!valid || {owner,blk,best,logits}!==saved)) `uvm_fatal("DECODE_HOLD","unstable output")
        saved={owner,blk,best,logits};held=valid&&!take;if(held) stalls++;
        if(valid && take) begin
            int win;
            logic [1023:0] ref_logits;
            if(!active || steps!=46 || blk!==4'(words) || scans!=10*(p+1))
                `uvm_fatal("DECODE_RETIRE","early or duplicate output")
            if($fscanf(fd[u],"%h %d",ref_logits,win)!=2 || logits!==ref_logits || best!==9'(win))
                `uvm_fatal("DECODE_HEAD",$sformatf("p=%d block=%d got=%d want=%d",p,blk,best,win))
            words++;
            if(blk==15) begin
                $display("PREDICT user=%0d pos=%0d id=%0d cycle=%0d",u,p,best,cyc);$fflush();
                active=0;n[u]++;retired++;
                if(n[u]<limit && $fscanf(fd[u],"%d",src[u])!=1) `uvm_fatal("DECODE_FILE","missing next input")
            end
        end
    end
    class decode_test extends uvm_test;
        `uvm_component_utils(decode_test)
        function new(string name,uvm_component parent);super.new(name,parent);endfunction
        task run_phase(uvm_phase phase);
            int f;
            phase.raise_objection(this);
            if(!$value$plusargs("DIR=%s",dir) || !$value$plusargs("COUNT=%d",limit) || limit<1 || limit>142)
                `uvm_fatal("DECODE_CONFIG","need image and limit")
            f=$fopen({dir,"/image.hex"},"r");
            for(int s=0;s<2;s++) begin
                fd[s]=$fopen($sformatf("%s/ref%0d.hex",dir,s),"r");
                if($fscanf(fd[s],"%d",src[s])!=1) `uvm_fatal("DECODE_FILE","no token")
            end
            repeat(5) @(negedge clk);rst_n=1;load=1;
            for(int i=0;i<28525;i++) begin
                addr=i;
                if($fscanf(f,"%h",image)!=1) `uvm_fatal("DECODE_FILE","short image")
                @(negedge clk);
            end
            load=0;$fclose(f);
            while(retired<2*limit) begin
                for(int s=0;s<2;s++) begin
                    req[s]=n[s]<limit;
                    fresh[s]=n[s]==0;
                    feedback[s]=n[s]>=15;
                    token[s]=feedback[s]?9'h1ff:9'(src[s]);
                end
                if(n[1]==23 && n[0]<28 && limit>=28) begin req[1]=0;pauses++;end
                take=cyc%41>13 && $urandom_range(3)!=0;
                @(negedge clk);
            end
            req=0;take=1;repeat(40) @(negedge clk);
            if(accepted!=2*limit || retired!=accepted || !stalls || kv_count!=5*retired ||
               checks!=retired*5524 || (limit>=28 && !pauses) || issued!=received ||
               issued!=(NETWORK?retired*131*48:0) || retries!=issued/48)
                `uvm_fatal("DECODE_COUNT",$sformatf("checks=%0d grants=%0d accepted=%0d replay=%0d",checks,issued,accepted,retries))
            `uvm_info("NEW_UVM_PASS",$sformatf("network=%b accepted=%0d retired=%0d kv=%0d checks=%0d logits=%0d transfers=%0d replays=%0d stalls=%0d cycles=%0d",NETWORK,accepted,retired,kv_count,checks,512*retired,issued*8,retries*8,stalls,cyc),UVM_NONE)
            phase.drop_objection(this);
        endtask
    endclass
    initial run_test();
endmodule
