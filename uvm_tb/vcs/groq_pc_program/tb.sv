`timescale 1ns/1ps
`include "uvm_macros.svh"
package pc_program_tests;
  import uvm_pkg::*;
  import groq_pkg::*;
  class program_test extends uvm_test;
    `uvm_component_utils(program_test)
    virtual groq_full_chip_if v;
    typedef logic [STREAM_WIDTH-1:0] vector_t;
    vector_t input0[2], input1[2], expected[2];
    int link_delay;
    function new(string name,uvm_component parent);
      super.new(name,parent);
    endfunction

    function groq_vliw_instr_t fetch(int chip,int slice,int pc);
      groq_vliw_instr_t op = '0;
      int slot = (pc>=14) ? 1 : 0;
      int offset = pc-(slot ? 14 : 2);
      op.target_slice=4'(slice);
      if(pc==0) begin
        op.icu_op=ICU_NOP_DELAY;
        op.nop_delay_cnt=1+(slice%3);
      end else if(pc==1 || pc==13) begin
        op.icu_op=ICU_SYNC_BARRIER;
        op.sync_mask='1;
      end else if(pc==26) op.icu_op=ICU_HALT;
      else if(slice==SLICE_MEM_W && offset==(chip ? 5 : 0)) begin
        op.mem_op=MEM_READ_WEST;
        op.dst_dir_west=1;
        op.mem_base_addr={4'd0,2'(chip+slot),10'(9+slot)};
      end else if(slice==SLICE_NIM && offset==(chip ? 7 : 2)) begin
        op.nim_op=chip ? NIM_ALLREDUCE_ADD : NIM_SEND;
        op.src_stream_a=5'd16;
        op.imm16=chip ? 0 : 1;
      end
      return op;
    endfunction

    task run_boot(int boot);
      int tx=0, releases=0, outputs=0;
      v.rst_n=0;
      v.chip0_icu_enable_i=0;
      v.chip1_icu_enable_i=0;
      v.chip0_imem_vliw_bundle_i='0;
      v.chip1_imem_vliw_bundle_i='0;
      repeat(4) @(negedge v.clk);
      v.rst_n=1;
      for(int slot=0;slot<2;slot++) begin
        for(int lane=0;lane<STREAM_WIDTH/8;lane++) begin
          int a,b,total;
          case((lane+slot+boot)%4)
            0: begin a=110+slot; b=35+boot; end
            1: begin a=-109-boot; b=-64+slot; end
            default: begin a=lane*3-47+boot*9; b=slot*17+lane-9; end
          endcase
          input0[slot][8*lane+:8]=8'(a);
          input1[slot][8*lane+:8]=8'(b);
          total=a+b;
          expected[slot][8*lane+:8]=8'(total>127 ? 127 : total< -128 ? -128 : total);
        end
        v.chip0_host_mem_w_wr_en_i=1;
        v.chip1_host_mem_w_wr_en_i=1;
        v.chip0_host_mem_w_bank_i=2'(slot);
        v.chip1_host_mem_w_bank_i=2'(slot+1);
        v.chip0_host_mem_w_addr_i=10'(9+slot);
        v.chip1_host_mem_w_addr_i=10'(9+slot);
        v.chip0_host_mem_w_data_i=input0[slot];
        v.chip1_host_mem_w_data_i=input1[slot];
        @(negedge v.clk);
      end
      if($test$plusargs("CHECK_PROGRAM_FLIP")) expected[1][0]^=1;
      v.chip0_host_mem_w_wr_en_i=0;
      v.chip1_host_mem_w_wr_en_i=0;
      v.chip0_icu_enable_i=1;
      v.chip1_icu_enable_i=1;
      repeat(42) begin
        for(int s=0;s<NUM_SLICES;s++) begin
          if($isunknown({v.chip0_pc_slice_o[s],v.chip1_pc_slice_o[s]}))
            `uvm_fatal("PROGRAM_PC","unknown fetch address")
          v.chip0_imem_vliw_bundle_i[s]=fetch(0,s,v.chip0_pc_slice_o[s]);
          v.chip1_imem_vliw_bundle_i[s]=fetch(1,s,v.chip1_pc_slice_o[s]);
        end
        @(posedge v.clk); #1;
        if({v.cluster_c2c_crc_err_o,v.cluster_collision_fault_o}!==2'b00)
          `uvm_fatal("PROGRAM_LINK","unexpected CRC or collision indication")
        if($isunknown({v.chip0_c2c_tx_valid_o,v.chip1_deskew_release_valid_o,v.chip1_stream_valid_east_o[SLICE_MEM_W][0]}))
          `uvm_fatal("PROGRAM_VALID","unknown transfer indication")
        if(v.chip0_c2c_tx_valid_o) tx++;
        if(v.chip1_deskew_release_valid_o) releases++;
        if(v.chip1_stream_valid_east_o[SLICE_MEM_W][0]) begin
          if(outputs>=2) `uvm_fatal("PROGRAM_EXTRA","more than two results")
          if(v.chip1_stream_data_east_o[SLICE_MEM_W][0]!==expected[outputs])
            `uvm_fatal("PROGRAM_RESULT",$sformatf("boot=%0d kernel=%0d expected=%h observed=%h",boot,outputs,expected[outputs],v.chip1_stream_data_east_o[SLICE_MEM_W][0]))
          outputs++;
        end
        @(negedge v.clk);
      end
      if({v.chip0_slice_halted_o,v.chip1_slice_halted_o}!=={(2*NUM_SLICES){1'b1}} ||
         v.chip0_barrier_release_cnt_o!==16'd2 || v.chip1_barrier_release_cnt_o!==16'd2 ||
         tx!=2 || releases!=2 || outputs!=2)
        `uvm_fatal("PROGRAM_COUNTS",$sformatf("halt=%h/%h barrier=%d/%d tx=%0d releases=%0d outputs=%0d",v.chip0_slice_halted_o,v.chip1_slice_halted_o,v.chip0_barrier_release_cnt_o,v.chip1_barrier_release_cnt_o,tx,releases,outputs))
      for(int s=0;s<NUM_SLICES;s++)
        if(v.chip0_pc_slice_o[s]!==16'd26 || v.chip1_pc_slice_o[s]!==16'd26)
          `uvm_fatal("PROGRAM_HALT","PC moved past final HALT")
    endtask
    task run_phase(uvm_phase phase);
      phase.raise_objection(this);
      if(!uvm_config_db#(virtual groq_full_chip_if)::get(this,"","vif",v))
        `uvm_fatal("CFG","missing cluster interface")
      if(!$value$plusargs("LINK_DELAY=%d",link_delay)) link_delay=0;
      v.c2c_link_delay_sel_i=2'(link_delay);
      v.expected_flight_cycles_i=5;
      for(int boot=0;boot<2;boot++) run_boot(boot);
      `uvm_info("NEW_UVM_PASS",$sformatf("boots=2 kernels=4 chips=2 slices_per_chip=%0d vector_bits=%0d link_delay=%0d",NUM_SLICES,STREAM_WIDTH,link_delay),UVM_NONE)
      phase.drop_objection(this);
    endtask
  endclass
endpackage
module tb_pc_program;
  import uvm_pkg::*;
  import pc_program_tests::*;
  bit clk;
  always #5 clk=~clk;
  groq_full_chip_if v(clk);
  groq_full_chip_dut_wrap dut(v);
  initial begin
    uvm_config_db#(virtual groq_full_chip_if)::set(null,"uvm_test_top","vif",v);
    run_test();
  end
endmodule
