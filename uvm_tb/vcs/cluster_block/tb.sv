`timescale 1ns/1ps
`include "uvm_macros.svh"
interface vector_if(input logic clk);
  logic rst_n,send,accept,ready,valid;
  logic [1:0] op;
  logic [3:0] pos;
  logic [127:0] x,residual,y;
endinterface
package block_pkg;
  import uvm_pkg::*;
  class block_test extends matrix_tests::matvec_test;
    `uvm_component_utils(block_test)
    virtual vector_if post;
    typedef bit [127:0] row_t;
    // Only 0..6 (input, six weights) enter 'actual' from the model file.
    // Every other matrix is filled exclusively from retired RTL results.
    row_t actual[21][8][16], gold[21][8][16];
    int matrices, vectors, macs;
    function new(string name,uvm_component parent);super.new(name,parent);endfunction
    task check_row(int stage,int stream_id,int pos,logic [127:0] result);
      if(result!==gold[stage][stream_id][pos])
        `uvm_fatal("BLOCK_BITS",$sformatf("stage=%0d stream=%0d token=%0d expected=%h got=%h",
          stage,stream_id,pos,gold[stage][stream_id][pos],result))
      actual[stage][stream_id][pos]=result;
      vectors++;
    endtask
    task vector_op(int stage,int op,int a,int skip);
      for(int s=0;s<8;s++) for(int r=0;r<16;r++) begin
        @(negedge v.clk);
        if(post.ready!==1) `uvm_fatal("VECTOR_READY","postprocessor still busy")
        post.x=actual[a][s][r];post.residual=actual[skip][s][r];
        post.op=op;post.pos=r;post.send=1;post.accept=0;
        @(negedge v.clk);post.send=0;
        while(post.valid!==1) @(negedge v.clk);
        check_row(stage,s,r,post.y);
        repeat((s+r)%3) begin
          @(negedge v.clk);
          if(post.valid!==1 || post.y!==actual[stage][s][r])
            `uvm_fatal("VECTOR_STABLE","postprocessor changed while blocked")
        end
        post.accept=1;
        @(negedge v.clk);post.accept=0;
      end
      `uvm_info("VECTOR_STAGE",$sformatf("stage=%0d checked=128",stage),UVM_NONE)
    endtask
    task matrix_op(int stage,int a,int weights,bit transpose_k=0);
      int n[8],out_n[8],tick_issued[8][16],count,finish;
      bit [7:0] due[int];
      @(negedge v.clk);
      v.rst_n=0;v.start_i=0;v.req_valid_i=0;v.req_row_i=0;v.req_dst_i=0;v.req_tag_i=0;
      v.dma_desc_valid_i=0;v.dma_data_valid_i=0;v.dma_data_i=0;
      v.dma_chip_i=0;v.dma_desc_i=0;v.dma_parity_i=0;
      v.rsp_ready_i=0;v.inject_crc_i=0;v.link_delay_i=8'h96;
      repeat(4) @(negedge v.clk);v.rst_n=1;
      for(int s=0;s<8;s++) for(int r=0;r<16;r++) begin
        image[s][16+r]=actual[a][s][r];
        if(transpose_k) begin
          for(int c=0;c<16;c++)
            image[s][r][8*c+:8]=actual[weights][s][c][8*r+:8];
        end else image[s][r]=actual[weights][s][r];
      end
      program_sram(32);
      for(int cycle=0;cycle<1000;cycle++) begin
        v.start_i=(cycle==0);
        for(int s=0;s<8;s++) begin
          v.req_valid_i[s]=(n[s]<16);
          v.req_row_i[s]=16+n[s];v.req_dst_i[s]=(s+1)%8;
          v.req_tag_i[s]=(stage<<16)+(s<<8)+n[s];
          v.rsp_ready_i[s]=((cycle+s)%37)>11;
        end
        #1;
        if(v.fatal_o!==0 || $isunknown({v.req_ready_o,v.commit_o,v.rsp_valid_o}))
          `uvm_fatal("BLOCK_HANDSHAKE","bad status")
        if(v.commit_o!==(due.exists(cycle)?due[cycle]:8'b0))
          `uvm_fatal("BLOCK_TIMING",$sformatf("readback mismatch on %0d",cycle))
        for(int s=0;s<8;s++) begin
          int d,r;
          bit visible;
          d=(s+1)%8;r=out_n[s];visible=0;
          if(r<n[s]) visible=(cycle>tick_issued[s][r]+26);
          if(v.rsp_valid_o[d]!==visible) `uvm_fatal("BLOCK_TIME","retirement visibility")
          if(visible) begin
            if(v.rsp_src_o[d]!==3'(s) || v.rsp_tag_o[d]!==((stage<<16)+(s<<8)+r))
              `uvm_fatal("BLOCK_TAG","wrong port, source or row")
            if(v.rsp_ready_i[d]) begin
              check_row(stage,s,r,v.rsp_data_o[d]);
              count++;out_n[s]++;macs+=256;
            end
          end
          if(v.req_valid_i[s] && v.req_ready_o[s]) begin
            tick_issued[s][n[s]]=cycle;
            if(!due.exists(cycle+26)) due[cycle+26]=0;
            due[cycle+26][d]=1;
            n[s]++;
          end
        end
        if(count==128) finish++;
        if(finish>32) break;
        @(negedge v.clk);
      end
      if(finish<=32) `uvm_fatal("BLOCK_TIMEOUT","matrix did not drain")
      matrices++;
      `uvm_info("MAT_STAGE",$sformatf("stage=%0d checked=%0d",stage,count),UVM_NONE)
    endtask
    task run_phase(uvm_phase phase);
      int fd;
      string file_name;
      phase.raise_objection(this);
      if (!uvm_config_db#(virtual matrix_if)::get(this,"","vif",v) ||
          !uvm_config_db#(virtual vector_if)::get(this,"","post",post)) `uvm_fatal("CFG","block interface")
      if (!$value$plusargs("FIXTURE=%s",file_name)) `uvm_fatal("FILE","missing fixture")
      fd=$fopen(file_name,"r");
      for(int s=0;s<8;s++) for(int a=0;a<21;a++) for(int r=0;r<16;r++) begin
        if($fscanf(fd,"%h",gold[a][s][r])!=1) `uvm_fatal("FILE","incomplete fixture")
        if(a<7) actual[a][s][r]=gold[a][s][r];
      end
      $fclose(fd);
      v.rst_n=0;post.rst_n=0;post.send=0;post.accept=0;
      repeat(4) @(negedge v.clk);post.rst_n=1;
      vector_op(7,0,0,0);          // pre-norm
      matrix_op(8,7,1);matrix_op(9,7,2);matrix_op(10,7,3); // Q,K,V
      if($test$plusargs("CORRUPT_Q")) actual[8][7][15]='0;
      matrix_op(11,8,9,1);         // Q K^T
      vector_op(12,1,11,0);        // causal Softmax
      matrix_op(13,12,10);         // A V
      matrix_op(14,13,4);          // output projection
      vector_op(15,2,14,0);        // first residual
      vector_op(16,0,15,0);        // pre-FFN norm
      matrix_op(17,16,5);
      vector_op(18,3,17,0);        // ReLU
      matrix_op(19,18,6);
      vector_op(20,2,19,15);       // second residual
      if(matrices!=8 || vectors!=1792 || macs!=262144) `uvm_fatal("BLOCK_COUNTS","incomplete")
      `uvm_info("NEW_UVM_PASS",$sformatf("matrices=%0d streams=8 positions=16 rows=%0d lanes=%0d macs=%0d",
                  matrices,vectors,vectors*16,macs),UVM_NONE)
      phase.drop_objection(this);
    endtask
  endclass
endpackage
module tb_block;
  import uvm_pkg::*;import block_pkg::*;
  tb_cluster_matvec cluster_top();
  vector_if post(cluster_top.clk);
  groq_block_vector aux(.clk(cluster_top.clk),.rst_n(post.rst_n),.valid_i(post.send),.ready_o(post.ready),
      .op_i(post.op),.position_i(post.pos),.vector_i(post.x),.residual_i(post.residual),
      .ready_i(post.accept),.valid_o(post.valid),.result_o(post.y));
  initial begin
    void'(block_test::get_type());
    uvm_config_db#(virtual vector_if)::set(null,"*","post",post);
  end
endmodule
