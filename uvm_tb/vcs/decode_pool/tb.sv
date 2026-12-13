`timescale 1ns/1ps
`include "uvm_macros.svh"
module batch_top;
    import uvm_pkg::*;
    bit clk,rst_n,load,take,clean;
    always #5 clk=~clk;
    bit [15:0] req,fresh,feedback;
    logic [15:0][8:0] token;
    logic [14:0] addr;
    logic [127:0] image;
    wire [15:0] grant;
    wire [3:0] owner;wire valid,error;
    wire [8:0] pos,best;
    wire [3:0] blk;
    wire [1023:0] logits;
    wire [7:0] fire,commit,crc;
    `ifdef ROLLING_TEST
    localparam bit ROLL=1;
    `else
    localparam bit ROLL=0;
    `endif
    `ifdef TAIL_TEST
    localparam bit TAIL=1;
    `else
    localparam bit TAIL=0;
    `endif
    groq_decode_pool #(.TAIL_LOAD(TAIL),.ROLLING(ROLL),.EARLY_ISSUE(ROLL),.DENSE(ROLL)) dut(.clk(clk),.rst_n(rst_n),.load_i(load),.stress_crc_i(!clean),.address_i(addr),
        .image_i(image),.request_i(req),.restart_i(fresh),.feedback_i(feedback),
        .token_i(token),.grant_o(grant),.valid_o(valid),.owner_o(owner),.error_o(error),
        .ready_i(take),.position_o(pos),.best_o(best),.block_o(blk),.logits_o(logits),
        .fire_o(fire),.commit_o(commit),.crc_o(crc));
    int n[16],fd[16],id[16],blocknum[16],stage_count[16],limit,cycle,checks[16],expected_beat;
    int overlap,total,users,goal,fill_tile,actrow;
    int steps,quota[16],eligible_at[16],last_id[16];
    bit variable_load,streaming,reload_matrices;
    bit swap_users;
    int generation[16],at_pos[16],prefetched,replacements;
    int reload_cycles,reload_count;
    logic [127:0] matrix_image[19293];
    int last_issue;
    int issued,retired,stalls,planes,acks,retries,fill,tiles,batches,singles;
    bit [15:0] busy;
    int due[int],flip[int],tags[int];
    bit held,serial,mix;
    logic [1040:0] saved;
    string dir;
    for(genvar u=0;u<16;u++) begin : checker_lane
        `define CORE dut.lane[u].decoder
        always @(posedge clk) if(rst_n && dut.active[u]) begin
            int s,width;
            logic [31:0] value,gold;
            s=`CORE.stage_o;
            if(s!=0 && (`CORE.token!==9'(id[u]) || `CORE.position_o!==9'(at_pos[u])))
                `uvm_fatal("BATCH_CONTEXT","feedback or position mismatch")
            if(s!=0) begin
                if(stage_count[u]>=46 || s!=(stage_count[u]==45?10:(stage_count[u]%9)+1))
                    `uvm_fatal("BATCH_STAGE","wrong stage")
                case(s)
                    2,3:width=128;
                    7:width=344;
                    8:width=172;
                    default:width=64;
                endcase
                for(int j=0;j<width;j++) begin
                    case(s)
                        1,4,6,8,10:value=`CORE.a[j];
                        2,3:value=`CORE.qkv[j];
                        5,9:value=`CORE.x[j];
                        7:value=`CORE.ff[j];
                        default:value='x;
                    endcase
                    if($fscanf(fd[u],"%h",gold)!=1 || value!==gold)
                        `uvm_fatal("BATCH_BITS",$sformatf("u=%d p=%d stage=%d j=%d got=%h want=%h",u,n[u],s,j,value,gold))
                    checks[u]++;
                end
                stage_count[u]++;
            end
        end
        `undef CORE
    end
    always @(posedge clk) if(rst_n) begin
        cycle++;
        if(error!==0 || $isunknown({grant,valid,fire,commit,crc}) || cycle>60000000)
            `uvm_fatal("BATCH_STATUS",$sformatf("cycle=%d phase=%d tile=%d mac=%b gather=%b",cycle,dut.phase,dut.tile,dut.mac_fault,dut.sum_fault))
        if(|grant) begin
            if((!ROLL && busy) || (busy & grant) || grant!==req) `uvm_fatal("BATCH_GRANT","partial or overlapping grant")
            if(streaming) $display("ADMIT mask=%04h cycle=%0d",grant,cycle);
            for(int s=0;s<16;s++) if(grant[s]) begin
                if(n[s]>=quota[s] || cycle<eligible_at[s]) `uvm_fatal("EARLY","illegal admission")
                if(at_pos[s]>=15 && (!feedback[s] || last_id[s]!=id[s])) `uvm_fatal("FEEDBACK","bad token")
            end
            if (|busy) prefetched+=$countones(grant);
            issued+=$countones(grant);busy=busy|grant;
            for(int s=0;s<16;s++) if(grant[s]) begin stage_count[s]=0;blocknum[s]=0;end
        end
        if (dut.launch_batch) begin
            if (streaming && ROLL) $display("BATCH mask=%04h cycle=%0d",dut.next_active,cycle);
            batches++;if($countones(dut.next_active)==1) singles++;
        end
        if(dut.push && dut.fill_ready) begin
            fill++;
            if(dut.pending) begin
                if(dut.target!==8'(fill_tile%131) || dut.staged!==4'(expected_beat) ||
                   dut.local_row!==6'(32*(fill_tile%131%2)+expected_beat))
                    `uvm_fatal("POOL_FILL","invalid weight page, tile or beat")
                if(dut.phase==dut.RUN) begin
                    if(dut.target[0]==dut.tile[0] || !dut.tx) `uvm_fatal("POOL_ALIAS","overwrite")
                    overlap++;
                end
                expected_beat++;
                if(expected_beat==16) begin expected_beat=0;fill_tile++;end
            end else begin
                if(dut.phase!=dut.FILL || dut.tile!==8'(tiles%131) ||
                   dut.local_row!=16+actrow || fill_tile!=tiles+1)
                    `uvm_fatal("POOL_ACT","stale or incomplete weights")
                actrow++;
                if(actrow==$countones(dut.cohort)) begin actrow=0;tiles++;end
            end
        end
        if(commit!==(due.exists(cycle)?8'hff:0) || crc!==(flip.exists(cycle)?8'hff:0))
            `uvm_fatal("BATCH_TIME","commit or CRC cycle mismatch")
        if(|fire) begin
            if(fire!==255 || dut.tx>=3*$countones(dut.cohort)) `uvm_fatal("BATCH_PAD","partial or padded issue")
            if(ROLL && dut.tx!=0 && cycle-last_issue!=2)
                `uvm_fatal("BATCH_II","missed or colliding issue slot")
            last_issue=cycle;
            due[cycle+26]=1;
            tags[cycle+27]=((tiles-1)%16)*512+(dut.tx/3)*4+dut.tx%3;
            if(!clean && dut.tx==1) flip[cycle+12]=1;
            planes++;
        end
        if(dut.response!==(tags.exists(cycle)?8'hff:0)) `uvm_fatal("BATCH_RETURN","missing or late response")
        if(|dut.response) for(int s=0;s<8;s++)
            if(dut.ret_tag[(s+1)%8]!==tags[cycle] || dut.source[(s+1)%8]!==3'(s))
                `uvm_fatal("BATCH_ROUTE","wrong origin or tag")
        due.delete(cycle);flip.delete(cycle);tags.delete(cycle);
        if(|commit)acks++;
        if(|crc)retries++;
        if(held && (!valid || saved!=={owner,blk,best,logits})) `uvm_fatal("BATCH_HOLD","output changed under stall")
        held=valid&&!take;saved={owner,blk,best,logits};if(held)stalls++;
        if(valid && take) begin
            int win;
            logic [1023:0] refrow;
            if(!busy[owner] || stage_count[owner]!=46 || at_pos[owner]!=pos || blocknum[owner]!=blk)
                `uvm_fatal("BATCH_EARLY","early or reordered result")
            if($fscanf(fd[owner],"%h %d",refrow,win)!=2 || logits!==refrow || best!==9'(win))
                `uvm_fatal("BATCH_LOGITS","wrong scores")
            blocknum[owner]++;
            if(blk==15) begin
                $display("PREDICT user=%0d pos=%0d id=%0d cycle=%0d",owner,pos,best,cycle);$fflush();
                last_id[owner]=best;
                eligible_at[owner]=cycle+1;
                if(variable_load && (n[owner]+owner)%7==3)
                    eligible_at[owner]=cycle+40000+$urandom_range(22000);
                n[owner]++;retired++;busy[owner]=0;at_pos[owner]++;
                if(swap_users && generation[owner]==0 && n[owner]==1+owner%3) begin
                    generation[owner]=1;at_pos[owner]=0;replacements++;
                    $fclose(fd[owner]);
                    fd[owner]=$fopen($sformatf("%s/ref%0d.hex",dir,(owner+7)%16),"r");
                    $display("REPLACE user=%0d ref=%0d cycle=%0d",owner,(owner+7)%16,cycle);
                end
                if(n[owner]<quota[owner] && $fscanf(fd[owner],"%d",id[owner])!=1) `uvm_fatal("BATCH_FILE","short")
            end
        end
    end
    class batch_test extends uvm_test;
        `uvm_component_utils(batch_test)
        function new(string name,uvm_component parent);super.new(name,parent);endfunction
        task run_phase(uvm_phase phase);
            int f;
            phase.raise_objection(this);
            if(!$value$plusargs("DIR=%s",dir) || !$value$plusargs("USERS=%d",users)) `uvm_fatal("BATCH_CONFIG","missing")
            streaming=$value$plusargs("STEPS=%d",steps);
            if(!streaming) steps=2;
            swap_users=$test$plusargs("SWAP");
            variable_load=$test$plusargs("VARIABLE");
            if(users<1 || users>16 || steps<1 || steps>512 || (variable_load && steps<16))
                `uvm_fatal("CONFIG","invalid context size")
            clean=$test$plusargs("CLEAN");mix=$test$plusargs("MIX");
            reload_matrices=$test$plusargs("RELOAD_MATRICES");
            if(reload_matrices && (!streaming || users!=1 || !clean || mix || variable_load || steps<=15))
                `uvm_fatal("RELOAD_CONFIG","requires a fixed single-user decode")
            f=$fopen({dir,"/image.hex"},"r");
            for(int s=0;s<16;s++) begin
                fd[s]=$fopen($sformatf("%s/ref%0d.hex",dir,s),"r");
                if($fscanf(fd[s],"%d",id[s])!=1) `uvm_fatal("BATCH_FILE","no input")
            end
            repeat(5) @(negedge clk);rst_n=1;load=1;
            for(int i=0;i<28525;i++) begin
                addr=i;if($fscanf(f,"%h",image)!=1) `uvm_fatal("BATCH_FILE","no image")
                if(reload_matrices && i<19293) matrix_image[i]=image;
                @(negedge clk);
            end
            load=0;
            goal=0;
            for(int s=0;s<16;s++) begin
                quota[s]=(s<users)?steps-(variable_load?s%8:0):0;
                goal+=quota[s];
                eligible_at[s]=cycle+1;
                if(variable_load && s>0) eligible_at[s]+=$urandom_range(30000);
                if(streaming) $display("USER u=%0d quota=%0d first=%0d",s,quota[s],eligible_at[s]);
            end
            while(retired<goal) begin
                // Serialize only matrix writes, preserving KV, prompt, scales and embedding.
                if(reload_matrices && !busy && retired>=15) begin
                    req=0;take=0;load=1;
                    for(int word=0;word<16768;word++) begin
                        addr=(word<14720)?(word/2944)*3449+word%2944:17245+word-14720;
                        image=matrix_image[addr];
                        @(posedge clk);
                        if(dut.store!==1 || dut.load_tile!==8'(word/128) ||
                           dut.offset[6:0]!==7'(word) || grant!==0 || valid!==0 || $isunknown(image))
                            `uvm_fatal("RELOAD_STORE","wrong matrix tile, shard or row")
                        @(negedge clk);
                        reload_cycles++;
                    end
                    load=0;reload_count++;
                    $display("RELOAD pos=%0d words=%0d",retired,reload_cycles);
                end
                for(int s=0;s<16;s++) begin
                    req[s]=!busy[s] && n[s]<quota[s] && cycle+1>=eligible_at[s];
                    if(mix && batches==0) req[s]=s%2==1;
                    if(mix && batches==1) req[s]=s%4!=1;
                    fresh[s]=at_pos[s]==0;feedback[s]=at_pos[s]>=15;token[s]=feedback[s]?9'h1ff:id[s];
                end
                take=(cycle-reload_cycles)%41>13 && $urandom_range(3)!=0;
                @(negedge clk);
            end
            req=0;take=1;repeat(40) @(negedge clk);
            for(int i=0;i<16;i++) begin
                if(n[i]!=quota[i]) `uvm_fatal("POOL_OWNER","wrong per-user retirement count")
                total+=checks[i];
            end
            if(reload_matrices && (reload_count!=steps-15 || reload_cycles!=16768*reload_count))
                `uvm_fatal("RELOAD_COUNT","missing reload")
            if(ROLL) begin
                if((users>1 && !prefetched) || (swap_users && replacements!=users))
                    `uvm_fatal("ROLL","missing overlap or replacement")
                $display("ROLL prefetched=%0d replacements=%0d",prefetched,replacements);
            end
            if(issued!=retired || busy || !stalls || total!=5524*retired ||
               tiles!=131*batches || planes!=131*retired*3 || acks!=planes || retries!=(clean?0:tiles) ||
               fill!=tiles*16+retired*131 || (mix && batches!=3) || overlap!=130*16*batches || fill_tile!=tiles)
                `uvm_fatal("BATCH_COUNT","wrong traffic totals")
            `uvm_info("NEW_UVM_PASS",$sformatf("requests=%0d retired=%0d batches=%0d singles=%0d tiles=%0d checks=%0d transfers=%0d replay=%0d local_writes=%0d stalls=%0d cycles=%0d overlap=%0d",issued,retired,batches,singles,tiles,total,8*planes,8*retries,8*fill,stalls,cycle,overlap),UVM_NONE)
            phase.drop_objection(this);
        endtask
    endclass
    initial run_test();
endmodule
