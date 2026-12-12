`timescale 1ns/1ps
`include "uvm_macros.svh"
interface head_if(input logic clk);
    logic rearm,can_rearm,valid,take,fault;
    logic [3:0] tile;
    logic [6:0] row;
    logic [31:0][31:0] logits;
    logic [8:0] best;
endinterface
package head_tests;
    import uvm_pkg::*;
    import matrix_tests::*;
    class head_test extends matvec_test;
        `uvm_component_utils(head_test)
        virtual head_if h;
        bit processing;
        int fd,bundles,rows,stalls,recoveries,clocks,batch;
        int outputs[16];
        logic [1023:0] logits[16];
        int best[16];
        function new(string name,uvm_component parent);super.new(name,parent);endfunction
        function logic [31:0] ident(int tile,int index);
            return (tile<<9)+((index/3)<<2)+index%3;
        endfunction
        task tile_run(int t);
            int tx,rx,count;
            int due[int],flips[int];
            bit held_output;
            logic [1043:0] saved;
            for(int s=0;s<8;s++) for(int i=0;i<80;i++)
                if($fscanf(fd,"%h",image[s][i])!=1) `uvm_fatal("HEAD_FILE","short image")
            for(int r=0;r<16;r++)
                if($fscanf(fd,"%h %d",logits[r],best[r])!=2) `uvm_fatal("HEAD_FILE","missing golden")
            program_sram(32);processing=1;
            for(int c=0;c<3000;c++) begin
                bit [7:0] fire;
                v.start_i=c==0;
                v.inject_crc_i=flips.exists(c)?8'hff:0;
                v.req_valid_i=tx<48?'1:'0;
                h.take=(c%129>=48 && $urandom_range(4)!=0);
                for(int s=0;s<8;s++) begin
                    v.req_tag_i[s]=ident(t,tx);
                    v.req_row_i[s]=16+tx/3;
                    v.req_dst_i[s]=(s+1)%8;
                end
                #1;
                fire=v.req_valid_i & v.req_ready_o;
                if(h.fault!==0 || v.fatal_o!==0 || $isunknown({h.valid,v.req_ready_o,v.rsp_valid_o,v.rsp_ready_i}))
                    `uvm_fatal("HEAD_FAULT",$sformatf("t=%0d c=%0d cluster=%b gather=%b",t,c,v.fatal_o,h.fault))
                if(v.commit_o!==(due.exists(c)?8'hff:8'h00))
                    `uvm_fatal("HEAD_COMMIT",$sformatf("cycle=%0d commits=%h",c,v.commit_o))
                if(v.crc_o!==(flips.exists(c)?8'hff:8'h00)) `uvm_fatal("HEAD_CRC","unexpected retry")
                if(due.exists(c)) count++;
                if(fire==8'hff) begin
                    due[c+26]=1;
                    if(tx%13==5) begin flips[c+12]=1;recoveries+=8;end
                    tx++;bundles++;
                end else if(fire!=0) `uvm_fatal("HEAD_ISSUE","unbalanced one-to-one grants")
                if(v.rsp_valid_o!==((rx<count-int'(due.exists(c)))?8'hff:8'h00))
                    `uvm_fatal("HEAD_VISIBLE",$sformatf("cycle=%0d rx=%0d count=%0d",c,rx,count))
                if(h.valid!==(&v.rsp_valid_o && rx%3==2)) `uvm_fatal("HEAD_VALID","wrong plane completion")
                if(&v.rsp_valid_o) begin
                    for(int s=0;s<8;s++) begin
                        int d;
                        logic [127:0] expected;
                        d=(s+1)%8;
                        expected=image[s][32+rx];
                        if($test$plusargs("SWAP_PLANE") && s==7 && rx==2) expected=image[s][33];
                        if(v.rsp_src_o[d]!==3'(s) || v.rsp_tag_o[d]!==ident(t,rx) || v.rsp_data_o[d]!==expected)
                            `uvm_fatal("HEAD_PLANE",$sformatf("t=%0d idx=%0d s=%0d got=%h want=%h",t,rx,s,v.rsp_data_o[d],expected))
                    end
                    if(v.rsp_ready_i!=={8{rx%3!=2 || h.take}}) `uvm_fatal("HEAD_READY","incorrect join")
                    if(&v.rsp_ready_i) rx++;
                end
                if(held_output && (!h.valid || {h.tile,h.row,h.best,h.logits}!==saved))
                    `uvm_fatal("HEAD_HOLD","changed output under backpressure")
                saved={h.tile,h.row,h.best,h.logits};held_output=h.valid && !h.take;
                if(held_output) stalls++;
                if(h.valid) begin
                    int r;
                    logic [1023:0] ref_row;
                    r=rows%16;ref_row=logits[r];
                    if($test$plusargs("FLIP_LOGIT") && t==1 && r==9) ref_row[999]^=1;
                    if(h.tile!==4'(t) || h.row!==7'(r) || h.logits!==ref_row || h.best!==9'(best[r]))
                        `uvm_fatal("HEAD_LOGIT",$sformatf("t=%0d r=%0d top=%0d/%0d got=%h want=%h",t,r,h.best,best[r],h.logits,ref_row))
                    if(h.take) begin
                        if(t==15) begin
                            outputs[r]=h.best;
                            $display("HEAD_TOKEN batch=%0d row=%0d next=%0d",batch,r,h.best);
                        end
                        rows++;
                    end
                end
                @(negedge v.clk);
                if(rx==48) break;
            end
            if(rx!=48 || tx!=48 || count!=48 || rows!=batch*256+16*(t+1) || h.can_rearm!==1)
                `uvm_fatal("HEAD_DRAIN",$sformatf("tile=%0d tx=%0d rx=%0d count=%0d rows=%0d",t,tx,rx,count,rows))
            v.start_i=0;v.req_valid_i=0;v.inject_crc_i=0;
            processing=0;h.rearm=1;@(negedge v.clk);h.rearm=0;
        endtask
        task run_phase(uvm_phase phase);
            string path,feedback;
            int rounds,reply,ack;
            phase.raise_objection(this);
            if(!uvm_config_db#(virtual matrix_if)::get(this,"","vif",v) ||
               !uvm_config_db#(virtual head_if)::get(this,"","head",h) ||
               !$value$plusargs("HEAD=%s",path)) `uvm_fatal("HEAD_CFG","missing interface or fixture")
            if(!$value$plusargs("ROUNDS=%d",rounds)) rounds=1;
            if(rounds<1 || rounds>8 || (rounds>1 && !$value$plusargs("FEEDBACK=%s",feedback)))
                `uvm_fatal("HEAD_CFG","invalid round count or feedback directory")
            fd=$fopen(path,"r");if(!fd) `uvm_fatal("HEAD_CFG","file missing")
            v.rst_n=0;v.start_i=0;v.dma_desc_valid_i=0;v.dma_data_valid_i=0;
            v.dma_desc_i=0;v.dma_data_i=0;v.dma_parity_i=0;v.dma_chip_i=0;
            v.link_delay_i=0;v.inject_crc_i=0;v.req_valid_i=0;v.req_dst_i=0;
            v.req_tag_i=0;v.req_row_i=0;h.take=0;h.rearm=0;
            repeat(5) @(negedge v.clk);v.rst_n=1;
            repeat(6) @(negedge v.clk);
            fork
                forever begin
                    @(posedge v.clk);clocks++;
                    if(v.fatal_o!==0 || h.fault!==0) `uvm_fatal("HEAD_PROTOCOL","unexpected cluster fault")
                    if(!processing && (|v.rsp_valid_o || |v.commit_o || h.valid))
                        `uvm_fatal("HEAD_SPURIOUS","extra output outside processing")
                end
            join_none
            for(batch=0;batch<rounds;batch++) begin
                if(batch>0) begin
                    // Block simulation time until the host consumes actual
                    // sampled IDs and supplies the next activation batch.
                    reply=$fopen({feedback,"/continue"},"r");
                    if(!reply || $fscanf(reply,"%d",ack)!=1 || ack!=batch)
                        `uvm_fatal("HEAD_FEEDBACK","wrong host sequence")
                    $fclose(reply);
                    fd=$fopen($sformatf("%s/%0d/head.hex",feedback,batch),"r");
                    if(!fd) `uvm_fatal("HEAD_FEEDBACK","missing next batch")
                end
                for(int t=0;t<16;t++) tile_run(t);
                $fclose(fd);
                if(rounds>1) begin
                    reply=$fopen($sformatf("%s/retired%0d.txt",feedback,batch),"w");
                    if(!reply) `uvm_fatal("HEAD_FEEDBACK","cannot record outputs")
                    for(int r=0;r<16;r++) $fdisplay(reply,"%0d",outputs[r]);
                    $fdisplay(reply,"END");
                    $fclose(reply);
                end
            end
            h.take=1;
            repeat(40) @(negedge v.clk);
            if(rows!=rounds*256 || bundles!=rounds*768 || !stalls || recoveries!=512*rounds || h.tile!==0 || h.row!==0)
                `uvm_fatal("HEAD_TOTAL","missing work or coverage")
            `uvm_info("NEW_UVM_PASS",$sformatf("positions=%0d logits=%0d transfers=%0d replays=%0d stalled=%0d cycles=%0d",16*rounds,8192*rounds,bundles*8,recoveries,stalls,clocks),UVM_NONE)
            phase.drop_objection(this);
        endtask
    endclass
endpackage
module tb_head;
    import uvm_pkg::*;import head_tests::*;
    bit clk; always #5 clk=~clk;
    head_if h(clk);
    matrix_if v(clk);
  groq_matvec_cluster #(.ACC_BYTES(1)) dut(
    .clk(clk),.rst_n(v.rst_n),.start_i(v.start_i),.rearm_i(h.rearm),.rearm_ready_o(h.can_rearm),.dma_chip_i(v.dma_chip_i),
    .dma_desc_valid_i(v.dma_desc_valid_i),.dma_data_valid_i(v.dma_data_valid_i),
    .dma_desc_i(v.dma_desc_i),.dma_data_i(v.dma_data_i),.dma_parity_i(v.dma_parity_i),
    .dma_desc_ready_o(v.dma_desc_ready_o),.dma_data_ready_o(v.dma_data_ready_o),.dma_done_o(v.dma_done_o),
    .link_delay_i(v.link_delay_i),.inject_crc_i(v.inject_crc_i),.req_valid_i(v.req_valid_i),
    .req_ready_o(v.req_ready_o),.req_dst_i(v.req_dst_i),.req_row_i(v.req_row_i),.req_tag_i(v.req_tag_i),
    .rsp_valid_o(v.rsp_valid_o),.rsp_ready_i(v.rsp_ready_i),.rsp_src_o(v.rsp_src_o),
    .rsp_tag_o(v.rsp_tag_o),.rsp_data_o(v.rsp_data_o),.commit_o(v.commit_o),.crc_o(v.crc_o),
    .issue_slot_o(v.issue_slot_o),.fatal_o(v.fatal_o));
    groq_head_reduce reduce(.clk(clk),.rst_n(v.rst_n),.valid_i(v.rsp_valid_o),
        .ready_o(v.rsp_ready_i),.src_i(v.rsp_src_o),.tag_i(v.rsp_tag_o),.data_i(v.rsp_data_o),
        .valid_o(h.valid),.ready_i(h.take),.tile_o(h.tile),.row_o(h.row),.logits_o(h.logits),
        .top1_o(h.best),.fault_o(h.fault));
    initial begin
        uvm_config_db#(virtual matrix_if)::set(null,"*","vif",v);
        uvm_config_db#(virtual head_if)::set(null,"*","head",h);
        run_test();
    end
    initial #2000000 $fatal(1,"timeout");
endmodule
