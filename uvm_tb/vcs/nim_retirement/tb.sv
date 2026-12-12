`timescale 1ns/1ps
`include "uvm_macros.svh"
interface reliable_if(input logic clk);
    logic rst_n,en,train,flush,ts1,ts2,lock,fault;
    logic [7:0] iv,ir,ov,take,flip,seqflip,arrive,crc,retry,commit,up,pending;
    logic [7:0][2:0] dst,src;
    logic [7:0][31:0] tag,ret;
    logic [7:0][127:0] data,result;
    logic [7:0][1:0] status;
endinterface
package reliable_tests;
    import uvm_pkg::*;
    class nim_test extends uvm_test;
        `uvm_component_utils(nim_test)
        typedef struct packed {
            bit [2:0] owner;
            bit [31:0] tag;
            bit [127:0] data;
            int accepted;
            int faults;
            bit [1:0] status;
        } item_t;
        virtual reliable_if v;
        item_t q[8][$],flight[8];
        int sent[8],done[8],first[8],lost[8];
        bit [7:0] active,scheduled;
        function new(string name,uvm_component parent);super.new(name,parent);endfunction
        task run_phase(uvm_phase phase);
            string mode;
            int state,stop_at,pressure,issued,commits,retired,good,failed,aborted;
            int flips,seqflips,retries,peak,held,cut_held,worst,skips,n,cut_retry,link_cuts;
            bit restart,mutated,steady,crossed;
            phase.raise_objection(this);
            if(!uvm_config_db#(virtual reliable_if)::get(this,"","vif",v) || !$value$plusargs("MODE=%s",mode))
                `uvm_fatal("CONFIG","missing interface or mode")
            v.rst_n=0;v.en=0;v.train=0;v.flush=0;v.ts1=0;v.ts2=0;v.lock=0;
            v.iv=0;v.dst=0;v.data=0;v.tag=0;v.take=0;v.flip=0;v.seqflip=0;
            repeat(4) @(negedge v.clk);
            v.rst_n=1;restart=1;n=mode=="wrap"?1024:256;
            steady=mode=="wrap" || mode=="isolate";
            for(int cycle=0;cycle<170000;cycle++) begin
                bit [7:0] arrivals,corrupt,want_retry,want_commit,blocked,want_ready;
                bit cut,running;
                int who[8];
                v.en=!((cycle%971)>=670 && cycle%971<675);
                v.train=cycle%359==31;
                v.flush=cycle%503==198;
                if(steady) begin v.en=1;v.train=0;v.flush=0;end
                v.ts1=cycle%3!=0;v.ts2=cycle%5!=0;v.lock=cycle%7!=0;
                cut=state!=4 || !v.en || v.train || v.flush;
                running=!cut && !restart;
                arrivals=0;corrupt=0;want_commit=0;blocked=0;want_ready=0;
                if(cut && |scheduled) cut_retry++;
                if(cut && |active) link_cuts++;
                want_retry=running ? scheduled : 0;
                scheduled=0;v.flip=0;v.seqflip=0;
                for(int s=0;s<8;s++) begin
                    v.iv[s]=sent[s]<n;v.tag[s]=32'hc5100000+sent[s]*8+s;
                    v.data[s]={v.tag[s],32'(sent[s]*91237+19*s),~v.tag[s],32'(sent[s]*379+98123*s)};
                    case(mode)
                        "hot","wrap": v.dst[s]=3;
                        "isolate": v.dst[s]=s;
                        "rotate": v.dst[s]=(s+sent[s])%8;
                        "mixed": v.dst[s]=sent[s]%5<3 ? 0 : (s^sent[s])%8;
                        default: `uvm_fatal("MODE","unknown mode")
                    endcase
                    v.take[s]=(cycle%449>=155 && $urandom_range(4)!=0);
                    if(s==0 && cycle<900) v.take[s]=0;
                    if(mode=="wrap" && cycle>=65000 && cycle<65600) v.take[s]=cycle>=65531;
                    if(mode=="isolate" && s==0 && cycle<12000) v.take[s]=0;
                end
                if(mode=="isolate" && cycle==12000) begin
                    if(done[0]!=0 || sent[0]!=8) `uvm_fatal("ISOLATION","bad stalled credit count")
                    for(int s=1;s<8;s++) if(done[s]!=n) `uvm_fatal("ISOLATION","other source did not drain")
                end
                for(int d=0;d<8;d++) if(active[d]) begin
                    int age,attempt;
                    age=cycle-flight[d].accepted;attempt=age/2;
                    blocked[flight[d].owner]=1;
                    want_commit[d]=cut || age==10;
                    if(running && age%2==0 && attempt>=1 && attempt<=4 &&
                       attempt<=flight[d].faults+1) begin
                        arrivals[d]=1;
                        if(attempt<=flight[d].faults) begin
                            corrupt[d]=1;
                            if((flight[d].tag[0]^attempt[0])!=0) begin
                                v.seqflip[d]=1;seqflips++;
                            end else v.flip[d]=1;
                            if(attempt<4) scheduled[flight[d].owner]=1;
                        end
                    end
                end
                #1;
                if(v.up!=={8{state==4}} || v.fault!==0 || v.pending!==active)
                    `uvm_fatal("NIM_LINK",$sformatf("cycle=%0d state=%0d up=%h fault=%b pending=%h want=%h",cycle,state,v.up,v.fault,v.pending,active))
                if($test$plusargs("LATE_PORT") && |arrivals && !mutated) begin arrivals[0]^=1;mutated=1;end
                if(v.arrive!==arrivals || v.crc!==corrupt || v.retry!==want_retry)
                    `uvm_fatal("NIM_ATTEMPT",$sformatf("cycle=%0d arrival=%h/%h crc=%h/%h retry=%h/%h",cycle,v.arrive,arrivals,v.crc,corrupt,v.retry,want_retry))
                if(v.commit!==want_commit)
                    `uvm_fatal("NIM_COMMIT",$sformatf("cycle=%0d got=%h want=%h",cycle,v.commit,want_commit))
                flips+=$countones(corrupt);retries+=$countones(want_retry);
                for(int d=0;d<8;d++) begin
                    item_t r;
                    who[d]=-1;
                    if(v.ov[d] !== (q[d].size()!=0)) `uvm_fatal("NIM_VALID","early, lost or duplicate")
                    if(q[d].size()) begin
                        r=q[d][0];
                        if($test$plusargs("BAD_STATUS") && r.status==1) r.status=0;
                        if({v.src[d],v.ret[d],v.status[d],v.result[d]}!=={r.owner,r.tag,r.status,r.data})
                            `uvm_fatal("NIM_RETIRE",$sformatf("cycle=%0d dest=%0d src=%0d tag=%h status=%0d/%0d data=%h/%h",
                            cycle,d,r.owner,r.tag,v.status[d],r.status,v.result[d],r.data))
                        if(v.take[d]) begin
                            void'(q[d].pop_front());retired++;done[r.owner]++;
                            if(cycle-r.accepted>worst) worst=cycle-r.accepted;
                            case(r.status)
                                0:good++;
                                1:failed++;
                                2:aborted++;
                                default:`uvm_fatal("NIM_PROTOCOL","invalid status")
                            endcase
                        end else begin held++; if(cut) cut_held++;end
                    end
                    if(want_commit[d]) begin
                        r=flight[d];r.status=cut?2:(r.faults==4?1:0);
                        if(r.status!=0) r.data=0;
                        q[d].push_back(r);commits++;
                    end
                    if(running && !active[d] && q[d].size()<8) begin
                        for(int k=0;k<8;k++) begin
                            int s;
                            s=(first[d]+k)%8;
                            if(who[d]<0 && v.iv[s] && !blocked[s] && v.dst[s]==d) who[d]=s;
                        end
                        if(who[d]>=0) begin
                            want_ready[who[d]]=1;
                            for(int s=0;s<8;s++) if(v.iv[s] && !blocked[s] && v.dst[s]==d) begin
                                if(s==who[d]) lost[s]=0;
                                else if(++lost[s]>7) `uvm_fatal("NIM_FAIR","starved source")
                                if(lost[s]>skips) skips=lost[s];
                            end
                        end
                    end
                end
                if(v.ir!==want_ready)
                    `uvm_fatal("NIM_READY",$sformatf("cycle=%0d ready=%h want=%h",cycle,v.ir,want_ready))
                for(int d=0;d<8;d++) begin
                    int s;
                    s=who[d];
                    if(want_commit[d]) active[d]=0;
                    if(s>=0) begin
                        first[d]=(s+1)%8;flight[d].owner=s;flight[d].tag=v.tag[s];flight[d].data=v.data[s];
                        flight[d].accepted=cycle;
                        flight[d].faults=steady ? ((mode=="isolate" && s==0 && sent[s]<128)?4:0) : (sent[s]+s)%5;
                        if(cycle<65536 && cycle+9>=65536) crossed=1;
                        active[d]=1;sent[s]++;issued++;
                    end
                    if(q[d].size()+active[d]>peak) peak=q[d].size()+active[d];
                    if(q[d].size()+active[d]>8) `uvm_fatal("NIM_CREDIT","capacity exceeded")
                end
                pressure+=$countones(v.iv & ~v.ir);
                restart=cut;
                if(!v.en || v.flush) state=0;
                else case(state)
                    0:state=1;1:if(v.ts1)state=2;2:if(v.ts2)state=3;
                    3:if(v.lock)state=4;4:if(v.train)state=5;5:state=1;
                endcase
                if(retired==8*n) begin stop_at++; if(stop_at>64) break; end
                @(negedge v.clk);
            end
            for(int s=0;s<8;s++) if(sent[s]!=n || done[s]!=n || q[s].size()) `uvm_fatal("NIM_LOSS","incomplete drain")
            if(mode=="wrap" && (!crossed || good!=8192 || failed || aborted || flips || retries))
                `uvm_fatal("NIM_WRAP","no clean transfer across the timestamp rollover")
            if(mode=="isolate" && (good!=1920 || failed!=128 || aborted || flips!=512 || retries!=384))
                `uvm_fatal("NIM_ISOLATE","unexpected cross-user error or missing recovery")
            if(!steady && (!failed || !aborted || !cut_retry || !cut_held || !retries || !seqflips))
                `uvm_fatal("NIM_CUT","missing active retrain or retry")
            if(issued!=commits || issued!=retired || !good || peak!=8 ||
               !held || !pressure || active!=0 || stop_at<64)
                `uvm_fatal("NIM_COVER",$sformatf("issued=%0d held=%0d cut_held=%0d peak=%0d",issued,held,cut_held,peak))
            `uvm_info("NEW_UVM_PASS",$sformatf("mode=%s accepted=%0d committed=%0d retired=%0d good=%0d retry_limit=%0d interrupted=%0d crc=%0d seq_errors=%0d retries=%0d max_age=%0d max_skips=%0d cut_in_flight=%0d cut_retry=%0d cut_held=%0d wrap=%0d",
                mode,issued,commits,retired,good,failed,aborted,flips,seqflips,retries,worst,skips,link_cuts,cut_retry,cut_held,crossed),UVM_NONE)
            phase.drop_objection(this);
        endtask
    endclass
endpackage
module tb_nim_retire;
    import uvm_pkg::*;import reliable_tests::*;
    bit clk;always #5 clk=~clk;
    reliable_if v(clk);
    groq_nim_pcs_fabric dut(.clk(clk),.rst_n(v.rst_n),.link_enable_i(v.en),.retrain_i(v.train),.soft_flush_i(v.flush),
       .ts1_i(v.ts1),.ts2_i(v.ts2),.lock_i(v.lock),.in_valid_i(v.iv),.in_ready_o(v.ir),.dst_i(v.dst),.tag_i(v.tag),
       .data_i(v.data),.out_valid_o(v.ov),.out_ready_i(v.take),.src_o(v.src),.tag_o(v.ret),.data_o(v.result),
       .status_o(v.status),.flip_data_i(v.flip),.flip_seq_i(v.seqflip),.arrival_o(v.arrive),.crc_o(v.crc),
       .retry_o(v.retry),.commit_o(v.commit),.up_o(v.up),.pending_o(v.pending),.fault_o(v.fault));
    initial begin uvm_config_db#(virtual reliable_if)::set(null,"*","vif",v);run_test();end
    initial #2000000 $fatal(1,"timeout");
endmodule
