`timescale 1ns/1ps
`include "uvm_macros.svh"
module tb_story_layer;
    import uvm_pkg::*;
    bit clk,rst_n,cfg,start,resume_layer,take,inject;
    bit lm,feedback;
    wire [3:0] block_id;
    wire [8:0] best;
    int pass_id,rounds,head_words,tokens_seen,tiles;
    int prefix[15];
    always #5 clk=~clk;
    logic [13:0] address;
    logic [127:0] word;
    logic [15:0][8:0] tokens;
    wire idle,valid,error;
    wire [3:0] row,chunk,stage;
    wire [7:0] fire,commit,crc;
    wire [127:0] data;
    groq_story_layer dut(.clk(clk),.rst_n(rst_n),.cfg_valid_i(cfg),.cfg_addr_i(address),.cfg_data_i(word),
        .head_i(lm),.feedback_i(feedback),.append_pos_i(4'd15),.vocab_block_o(block_id),.best_o(best),
        .start_i(start),.continue_i(resume_layer),.inject_i(inject),.tokens_i(tokens),
        .idle_o(idle),.valid_o(valid),.error_o(error),.ready_i(take),.token_o(row),
        .word_o(chunk),.stage_o(stage),.data_o(data),.issue_o(fire),.commit_o(commit),.crc_o(crc));
    string directory;
    int depth,layer_id,fd,golden,trace_fd;
    int issued,committed,replays,cycles,checks,phases,expected_stage,outputs,stalls,compute_cycles;
    int due[int],events[int];
    int plane_fd,received;
    function automatic logic [31:0] stamp(int bundle);
        return {19'd0,4'(bundle/48),7'((bundle%48)/3),2'(bundle%3)};
    endfunction
    task automatic check_planes();
        if(dut.mac.resp!==(due.exists(cycles-1)?8'hff:8'h00))
            `uvm_fatal("PLANE_TIME","expected readback visibility one cycle after commit")
        if(|dut.mac.resp) begin
            if(dut.mac.accept!==8'hff) `uvm_fatal("PLANE_ACK","reduction refused a response")
            for(int src=0;src<8;src++) begin
                logic [127:0] want;
                int d;
                d=(src+1)%8;
                if($fscanf(plane_fd,"%h",want)!=1) `uvm_fatal("PLANE_FILE","short oracle")
                if($test$plusargs("BAD_PLANE") && received==50 && src==7) want[86]^=1;
                if(dut.mac.origin[d]!==3'(src) || dut.mac.returned[d]!==stamp(received) || dut.mac.result[d]!==want)
                    `uvm_fatal("PLANE_DATA",$sformatf("bundle=%0d src=%0d dst=%0d tag=%h want_tag=%h data=%h want=%h",
                        received,src,d,dut.mac.returned[d],stamp(received),dut.mac.result[d],want))
            end
            received++;
        end
        if(|fire) begin
            for(int src=0;src<8;src++) begin
                if(dut.mac.tag[src]!==stamp(issued/8) || dut.mac.dst[src]!==3'(src+1)
                   || dut.mac.address[src]!==10'(16+(issued/8)%48/3))
                    `uvm_fatal("PLANE_ISSUE","wrong route, row or tag")
            end
        end
    endtask
    bit held;
    logic [148:0] saved;
    logic [31:0] expected[16][64];
    function automatic logic [31:0] observe(int s,pos,k);
        case(s)
            1,4,6,8,10:return dut.a[pos][k];
            2,3:return dut.qkv[pos][k];
            5,9:return dut.x[pos][k];
            7:return dut.ff[pos][k];
            default:return 'x;
        endcase
    endfunction
    task automatic inspect(int s);
        int width,kind,columns;
        logic [31:0] ref_word,got;
        case(s)
            2,3:width=128;
            7:width=344;
            8:width=172;
            default:width=64;
        endcase
        if($fscanf(golden,"%d %d",kind,columns)!=2 || s!=expected_stage || kind!=s || width!=columns)
            `uvm_fatal("LAYER_ORDER",$sformatf("layer=%0d phase=%0d expected=%0d",layer_id,s,expected_stage))
        for(int i=0;i<16;i++) for(int k=0;k<width;k++) begin
            if($fscanf(golden,"%h",ref_word)!=1) `uvm_fatal("LAYER_FILE","missing golden lane")
            got=observe(s,i,k);
            if($test$plusargs("BAD_K") && s==3 && i==9 && k==79) ref_word[7]^=1;
            if(got!==ref_word)
                `uvm_fatal("LAYER_BITS",$sformatf("layer=%0d stage=%0d pos=%0d lane=%0d got=%h want=%h",layer_id,s,i,k,got,ref_word))
            if(s==9) expected[i][k]=ref_word;
            checks++;
        end
        expected_stage++;phases++;
        $display("LAYER_CHECK layer=%0d stage=%0d lanes=%0d cycle=%0d",layer_id,s,width*16,cycles);
        $fflush();
    endtask
    always @(posedge clk) if(rst_n) begin
        cycles++;
        if(!idle) compute_cycles++;
        if(error!==0 || $isunknown({fire,commit,valid,crc,idle,stage}) || cycles>410000)
            `uvm_fatal("LAYER_STATUS",$sformatf("layer=%0d tile=%0d state=%0d cycle=%0d error=%b",layer_id,dut.tile,dut.state,cycles,error))
        if(commit!==(due.exists(cycles)?8'hff:0) || crc!==(events.exists(cycles)?8'hff:0))
            `uvm_fatal("LAYER_TIMING",$sformatf("cycle=%0d commit=%h crc=%h",cycles,commit,crc))
        check_planes();
        if(|fire) begin
            if(fire!==8'hff) `uvm_fatal("LAYER_GRANT","partial grant")
            if(inject && (issued/8)%48==13) events[cycles+12]=1;
            due[cycles+26]=1;issued+=8;
        end
        committed+=$countones(commit);replays+=$countones(crc);
        if(stage) inspect(stage);
        if(held && (!valid || {lm ? {block_id,best} : 13'd0,row,chunk,data}!==saved)) `uvm_fatal("LAYER_STALL","changed output under backpressure")
        held=valid && !take;saved={lm ? {block_id,best} : 13'd0,row,chunk,data};if(held) stalls++;
        if(valid && lm) begin
            logic [127:0] want;
            int top;
            if(expected_stage!=11 || block_id!==4'(head_words/128) || row!==4'(head_words/8) || chunk!==4'(head_words%8))
                `uvm_fatal("HEAD_ORDER","wrong logical block")
            if(take) begin
                if($fscanf(golden,"%h %d",want,top)!=2) `uvm_fatal("HEAD_FILE","missing logit")
                if($test$plusargs("BAD_TOP") && head_words==2039) top^=1;
                if(data!==want || best!==9'(top))
                    `uvm_fatal("HEAD_SCORE",$sformatf("pass=%0d word=%0d got=%h want=%h best=%0d/%0d",pass_id,head_words,data,want,best,top))
                if(block_id==15 && chunk==7) begin
                    if(!pass_id && row<15) prefix[row]=best;
                    if(pass_id && row<15 && best!=prefix[row]) `uvm_fatal("LOOKAHEAD","changed causal prefix")
                    $display("SAMPLED pass=%0d pos=%0d next=%0d",pass_id,row,best);tokens_seen++;
                end
                head_words++;
            end
        end else if(valid) begin
            if(expected_stage!=10 || row!==4'(outputs/16) || chunk!==4'(outputs%16))
                `uvm_fatal("LAYER_EGRESS","missing, early or reordered output")
            for(int k=0;k<4;k++) if(data[32*k+:32]!==expected[row][chunk*4+k])
                `uvm_fatal("LAYER_EGRESS","wrong data")
            if(take) begin
                $fdisplay(trace_fd,"%0d %0d %0d %032h",layer_id,row,chunk,data);
                outputs++;
            end
        end
    end
    task automatic load_file(string path,int base,words);
        int file;
        file=$fopen(path,"r");
        if(!file) `uvm_fatal("LAYER_INPUT",path)
        for(int i=0;i<words;i++) begin
            if($fscanf(file,"%h",word)!=1 || !idle) `uvm_fatal("LAYER_INPUT","short image or busy")
            cfg=1;address=base+i;
            @(negedge clk);
        end
        cfg=0;$fclose(file);
    endtask
    task automatic command();
        start=1;
        @(negedge clk);start=0;feedback=0;
        do begin
            take=(cycles%89>=23 && $urandom_range(3)!=0);
            @(negedge clk);
        end while(!idle);
        $fclose(golden);
    endtask
    task automatic execute();
        string dir;
        if(!$value$plusargs("DIR=%s",directory) || !$value$plusargs("DEPTH=%d",depth) || !(depth inside {1,5}))
            `uvm_fatal("LAYER_CFG","need directory and depth")
        inject=$test$plusargs("INJECT");
        fd=$fopen({directory,"/tokens.hex"},"r");
        for(int i=0;i<16;i++) if($fscanf(fd,"%h",tokens[i])!=1) `uvm_fatal("TOKENS","bad prompt")
        $fclose(fd);
        trace_fd=$fopen("retired.txt","w");
        repeat(5) @(negedge clk);rst_n=1;@(negedge clk);
        load_file({directory,"/emb.hex"},4096,8192);
        rounds=$test$plusargs("FEEDBACK")?2:1;
        if(rounds==2 && depth!=5) `uvm_fatal("LAYER_CONFIG","feedback requires all layers")
        for(pass_id=0;pass_id<rounds;pass_id++) begin
            dir=pass_id==0 ? directory : {directory,"/next"};
            plane_fd=$fopen({dir,"/planes.hex"},"r");
            if(!plane_fd) `uvm_fatal("PLANE_FILE","missing byte planes")
            lm=0;
            for(layer_id=0;layer_id<depth;layer_id++) begin
                load_file($sformatf("%s/layer%0d.hex",directory,layer_id),0,3449);
                golden=$fopen($sformatf("%s/ref%0d.hex",dir,layer_id),"r");
                expected_stage=1;resume_layer=(layer_id!=0);feedback=(pass_id!=0 && layer_id==0);
                command();
                if(expected_stage!=10 || outputs!=256*(pass_id*depth+layer_id+1))
                    `uvm_fatal("LAYER_DRAIN","missing outputs")
            end
            if(depth==5) begin
                lm=1;resume_layer=1;
                load_file({directory,"/head.hex"},0,2048);
                load_file({directory,"/last.hex"},3128,16);
                golden=$fopen({dir,"/logits.hex"},"r");
                expected_stage=10;
                command();
                if(head_words!=2048*(pass_id+1) || tokens_seen!=16*(pass_id+1) || expected_stage!=11)
                    `uvm_fatal("HEAD_COUNT","lost or duplicate predictions")
                // Poison the host ID bus. The second pass must reuse the
                // internal prefix and append the actual position-14 winner.
                tokens='1;
            end
            $fclose(plane_fd);
        end
        take=1;repeat(48) @(negedge clk);$fclose(trace_fd);
        tiles=(depth*23+(depth==5?16:0))*rounds;
        if(phases!=(9*depth+(depth==5))*rounds || issued!=tiles*48*8 || committed!=issued || 8*received!=issued || !stalls ||
           replays!=(inject?tiles*8:0) || outputs!=256*depth*rounds)
            `uvm_fatal("LAYER_COUNT","incorrect totals")
    endtask
    class layer_test extends uvm_test;
        `uvm_component_utils(layer_test)
        function new(string name,uvm_component parent);super.new(name,parent);endfunction
        task run_phase(uvm_phase phase);
            phase.raise_objection(this);execute();
            `uvm_info("NEW_UVM_PASS",$sformatf("depth=%0d passes=%0d logits=%0d predictions=%0d stages=%0d lanes=%0d transfers=%0d commits=%0d received=%0d replay=%0d outputs=%0d stalled=%0d cycles=%0d busy=%0d",depth,rounds,head_words*4,tokens_seen,phases,checks,issued,committed,received*8,replays,outputs,stalls,cycles,compute_cycles),UVM_NONE)
            phase.drop_objection(this);
        endtask
    endclass
    initial run_test();
endmodule
