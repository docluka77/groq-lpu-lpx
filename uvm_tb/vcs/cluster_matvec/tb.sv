`timescale 1ns/1ps
`include "uvm_macros.svh"
interface matrix_if(input logic clk);
  logic rst_n,start_i,dma_desc_valid_i,dma_data_valid_i;
  logic dma_desc_ready_o,dma_data_ready_o,dma_done_o,issue_slot_o,fatal_o;
  logic [2:0] dma_chip_i;
  logic [127:0] dma_desc_i,dma_data_i;
  logic [15:0] dma_parity_i;
  logic [7:0] link_delay_i,inject_crc_i,req_valid_i,req_ready_o;
  logic [7:0] rsp_ready_i,rsp_valid_o,commit_o,crc_o;
  logic [7:0][2:0] req_dst_i,rsp_src_o;
  logic [7:0][9:0] req_row_i;
  logic [7:0][31:0] req_tag_i,rsp_tag_o;
  logic [7:0][127:0] rsp_data_o;
endinterface
package matrix_tests;
  import uvm_pkg::*;
  class matvec_test extends uvm_test;
    `uvm_component_utils(matvec_test)
    typedef struct packed {
      bit [31:0] tag;
      bit [2:0] src;
      bit [127:0] value;
      int accepted;
    } record_t;
    virtual matrix_if v;
    record_t expected[8][$];
    bit [127:0] image[8][272];
    int sent[8],retired[8],skips[8],last[8];
    int issued,completed,commits,held,service,peak,wait_max,age_max,crc_count;
    int per_source;
    string mode;
    function new(string name,uvm_component parent); super.new(name,parent); endfunction
    task load_sram();
      string file_name;
      int fd;
      if (!$value$plusargs("VECTORS=%s",file_name)) `uvm_fatal("FILE","vectors")
      fd=$fopen(file_name,"r");
      if(!fd) `uvm_fatal("FILE","open failed")
      for(int s=0;s<8;s++) begin
        for(int row=0;row<272;row++)
          if($fscanf(fd,"%h",image[s][row])!=1) `uvm_fatal("FILE","short image")
      end
      $fclose(fd);
      program_sram(144);
    endtask
    task program_sram(int rows);
      for(int s=0;s<8;s++) begin
        v.dma_chip_i=s; v.dma_desc_i=0;
        v.dma_desc_i[1:0]=1; v.dma_desc_i[31:24]=1; v.dma_desc_i[39:32]=rows;
        v.dma_desc_valid_i=1;
        do @(posedge v.clk); while(v.dma_desc_ready_o!==1);
        @(negedge v.clk); v.dma_desc_valid_i=0;
        for (int row=0;row<rows;row++) begin
          v.dma_data_i=image[s][row]; v.dma_data_valid_i=1;
          for(int k=0;k<16;k++) v.dma_parity_i[k]=^image[s][row][8*k+:8];
          do @(posedge v.clk); while (v.dma_data_ready_o!==1);
          @(negedge v.clk);
        end
        v.dma_data_valid_i=0;
        repeat(3) @(negedge v.clk);
        if(v.fatal_o!==0) `uvm_fatal("DMA","load failed")
      end
    endtask
    // The oracle is driven only by the public request handshake. It
    // independently predicts arbitration, commit and visible retirement.
    task campaign();
      int cycle, first_slot, winner, dst, row_id, injected;
      bit [7:0] corrupt_at[int], crc_due[int];
      int due[8][$];
      record_t rec;
      bit [7:0] want;
      first_slot=-1;
      for(cycle=0;cycle<per_source*100+4000+(mode=="isolate"?68000:0);cycle++) begin
        v.start_i=cycle==0;
        v.inject_crc_i=corrupt_at.exists(cycle) ? corrupt_at[cycle] : '0;
        for(int s=0;s<8;s++) begin
          row_id=(sent[s]*73+19*s)%128;
          v.req_valid_i[s]=(sent[s]<per_source);
          v.req_row_i[s]=16+row_id;
          v.req_tag_i[s]=8*sent[s]+s;
          case(mode)
            "hot": v.req_dst_i[s]=3;
            "isolate": v.req_dst_i[s]=(s+1)%8;
            "rotate": v.req_dst_i[s]=(s+sent[s])%8;
            "mixed": v.req_dst_i[s]=((sent[s]%9)<6)?0:((s^sent[s])%8);
            default: `uvm_fatal("CFG","bad mode")
          endcase
          v.rsp_ready_i[s]=!((cycle%397)>=150 && (cycle%397)<270)
              && ((cycle+11*s)%7!=0) && (mode!="mixed" || $urandom_range(2)!=0);
        end
        if(mode=="isolate" && cycle<68000) v.rsp_ready_i[0]=0;
        if(mode=="isolate" && cycle==68000) begin
          if(retired[7]!=0 || sent[7]!=8) `uvm_fatal("CREDIT","blocked port must stop at eight reservations")
          for(int s=0;s<7;s++) if(retired[s]!=per_source)
            `uvm_fatal("ISOLATION","unrelated destination failed to drain")
        end
        #1;
        if (v.fatal_o!==0 || $isunknown({v.req_ready_o,v.commit_o,v.rsp_valid_o,v.crc_o,v.issue_slot_o}))
          `uvm_fatal("SERVICE",$sformatf("cycle=%0d fatal=%b",cycle,v.fatal_o))
        if(v.crc_o!==(crc_due.exists(cycle)?crc_due[cycle]:8'b0))
          `uvm_fatal("CRC_ROUTE",$sformatf("cycle=%0d expected=%h got=%h",cycle,crc_due.exists(cycle)?crc_due[cycle]:8'b0,v.crc_o))
        crc_count+=$countones(v.crc_o);
        if (v.issue_slot_o && first_slot<0) begin
          first_slot=cycle;
          if(cycle<33 || cycle>36) `uvm_fatal("BOOT","warm-up latency")
        end
        if(first_slot>=0 && v.issue_slot_o!==((cycle-first_slot)%4==0))
          `uvm_fatal("CADENCE","issue interval changed")
        want=0;
        for(int d=0;d<8;d++) begin
          bit due_now,visible;
          due_now=0;visible=0;
          if(due[d].size()) due_now=(due[d][0]==cycle);
          if(v.commit_o[d]!==due_now) `uvm_fatal("COMMIT",$sformatf("cycle=%0d port=%0d",cycle,d))
          if(due_now) begin void'(due[d].pop_front()); commits++; end
          if(expected[d].size()) visible=expected[d][0].accepted+26<cycle;
          if (v.rsp_valid_o[d]!==visible) `uvm_fatal("RETIRE_TIME",$sformatf("cycle=%0d port=%0d",cycle,d))
          if(visible) begin
            rec=expected[d][0];
            if({v.rsp_src_o[d],v.rsp_tag_o[d],v.rsp_data_o[d]}!=={rec.src,rec.tag,rec.value})
              `uvm_fatal("RETIRE_BITS",$sformatf("cycle=%0d port=%0d expected=%h/%h received=%h/%h",
                cycle,d,rec.tag,rec.value,v.rsp_tag_o[d],v.rsp_data_o[d]))
            if(v.rsp_ready_i[d]) begin
              void'(expected[d].pop_front()); completed++;retired[rec.src]++;
              if(cycle-rec.accepted>age_max) age_max=cycle-rec.accepted;
            end else held++;
          end
          if(expected[d].size()>=8 || !v.issue_slot_o) continue;
          winner=-1;
          for(int k=0;k<8;k++) begin
            int candidate;
            candidate=(last[d]+k)%8;
            if(winner<0 && v.req_valid_i[candidate] && v.req_dst_i[candidate]==d) winner=candidate;
          end
          if(winner>=0) begin
            want[winner]=1;
            last[d]=(winner+1)%8;
            for(int s=0;s<8;s++) if(v.req_valid_i[s] && v.req_dst_i[s]==d) begin
              if(s==winner) skips[s]=0;
              else begin
                skips[s]++;
                if(skips[s]>wait_max) wait_max=skips[s];
                if(skips[s]>=8) `uvm_fatal("STARVE","missed eight service opportunities")
              end
            end
          end
        end
        if(v.req_ready_o!==want) `uvm_fatal("ARBITER",$sformatf("cycle=%0d want=%h got=%h",cycle,want,v.req_ready_o))
        for(int s=0;s<8;s++) if(v.req_valid_i[s] && v.req_ready_o[s]) begin
          dst=v.req_dst_i[s];
          if($test$plusargs("RECOVER") && (issued%17==3 || (mode=="isolate" && sent[s]==0))) begin
            int arrival;
            arrival=cycle+12+int'(v.link_delay_i[s]);
            if(!corrupt_at.exists(cycle+12)) corrupt_at[cycle+12]=0;
            if(!crc_due.exists(arrival)) crc_due[arrival]=0;
            corrupt_at[cycle+12][s]=1;
            crc_due[arrival][dst]=1;
            injected++;
          end
          rec.tag=v.req_tag_i[s];rec.src=s;rec.accepted=cycle;
          rec.value=image[s][144+v.req_row_i[s]-16];
          if($test$plusargs("FLIP_RESULT") && issued==0) rec.value[79]^=1;
          if($test$plusargs("WRONG_PORT") && issued==0) dst=(dst+1)%8;
          expected[dst].push_back(rec);
          due[dst].push_back(cycle+26+($test$plusargs("LATE_COMMIT") && issued==0));
          if(expected[dst].size()>peak) peak=expected[dst].size();
          issued++;sent[s]++;
        end
        if(completed==per_source*8) begin
          if(!service) service=cycle;
          if(cycle>=service+40) break;
        end
        @(negedge v.clk);
      end
      if(crc_count!=injected || ($test$plusargs("RECOVER") && injected==0))
        `uvm_fatal("REPLAY",$sformatf("injected=%0d observed=%0d",injected,crc_count))
      if(mode=="hot" && (wait_max!=7 || (per_source>=2048 && service-first_slot<65536)))
        `uvm_fatal("ENDPOINT_COVER","missing full incast or time rollover")
      if(!service || completed!=issued || commits!=issued || held==0 || peak!=8)
        `uvm_fatal("COUNTS",$sformatf("sent=%0d commit=%0d retired=%0d peak=%0d stalls=%0d",issued,commits,completed,peak,held))
      for(int s=0;s<8;s++) if(retired[s]!=per_source || expected[s].size() || due[s].size())
        `uvm_fatal("DRAIN","source incomplete")
      `uvm_info("NEW_UVM_PASS",$sformatf("mode=%s issued=%0d committed=%0d retired=%0d cycles=%0d peak=%0d held=%0d max_skips=%0d max_age=%0d crc=%0d",
        mode,issued,commits,completed,service-first_slot+1,peak,held,wait_max,age_max,crc_count),UVM_NONE)
    endtask
    task run_phase(uvm_phase phase);
      phase.raise_objection(this);
      if (!uvm_config_db#(virtual matrix_if)::get(this,"","vif",v)) `uvm_fatal("CONFIG","vif")
      if(!$value$plusargs("COUNT=%d",per_source)||!$value$plusargs("MODE=%s",mode)) `uvm_fatal("CFG","args")
      v.rst_n=0;v.start_i=0;v.dma_desc_valid_i=0;v.dma_data_valid_i=0;
      v.dma_desc_i=0;v.dma_data_i=0;v.dma_parity_i=0;v.dma_chip_i=0;
      v.link_delay_i=8'haa;v.inject_crc_i=0;v.req_valid_i=0;v.req_dst_i=0;
      v.req_row_i=0;v.req_tag_i=0;v.rsp_ready_i=0;
      repeat(5) @(negedge v.clk);v.rst_n=1;
      repeat(6) @(negedge v.clk);
      load_sram();campaign();
      phase.drop_objection(this);
    endtask
  endclass
endpackage
module tb_cluster_matvec;
  import uvm_pkg::*; import matrix_tests::*;
  bit clk; always #5 clk=~clk;
  matrix_if v(clk);
  groq_matvec_cluster dut(
    .clk(clk),.rst_n(v.rst_n),.start_i(v.start_i),.rearm_i(1'b0),.rearm_ready_o(),.dma_chip_i(v.dma_chip_i),
    .dma_desc_valid_i(v.dma_desc_valid_i),.dma_data_valid_i(v.dma_data_valid_i),
    .dma_desc_i(v.dma_desc_i),.dma_data_i(v.dma_data_i),.dma_parity_i(v.dma_parity_i),
    .dma_desc_ready_o(v.dma_desc_ready_o),.dma_data_ready_o(v.dma_data_ready_o),.dma_done_o(v.dma_done_o),
    .link_delay_i(v.link_delay_i),.inject_crc_i(v.inject_crc_i),.req_valid_i(v.req_valid_i),
    .req_ready_o(v.req_ready_o),.req_dst_i(v.req_dst_i),.req_row_i(v.req_row_i),.req_tag_i(v.req_tag_i),
    .rsp_valid_o(v.rsp_valid_o),.rsp_ready_i(v.rsp_ready_i),.rsp_src_o(v.rsp_src_o),
    .rsp_tag_o(v.rsp_tag_o),.rsp_data_o(v.rsp_data_o),.commit_o(v.commit_o),.crc_o(v.crc_o),
    .issue_slot_o(v.issue_slot_o),.fatal_o(v.fatal_o));
  always @(posedge clk) if (v.rst_n && dut.started && $test$plusargs("TRACE"))
    $display("T %d %h/%h release=%h/%h sink=%h/%h read=%h/%h err=%h mx=%h vx=%h",
      dut.tick,dut.sent,dut.expected_send,dut.released,dut.due[15],dut.sink,dut.due[23],
      dut.readback,dut.due[26],dut.sync_error,
      dut.cluster.gen_chip[0].u_lpu.mxm_w_out_data,dut.cluster.gen_chip[0].u_lpu.vxm_out_data);
  initial begin
    uvm_config_db#(virtual matrix_if)::set(null,"*","vif",v);
    run_test();
  end
  initial #5000000 $fatal(1,"TIMEOUT");
endmodule
