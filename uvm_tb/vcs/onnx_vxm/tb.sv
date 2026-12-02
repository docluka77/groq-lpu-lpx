`timescale 1ns/1ps
`include "uvm_macros.svh"
interface operator_if(input logic clk);
  import uvm_pkg::*;
  logic rst_n,vi,vo;
  logic [3:0] op;
  logic [2:0] shift;
  logic [127:0] a,b,c,result;
  logic [511:0] bias,wide;
  task automatic exercise();
    string path;
    int fd,fields,n,bad;
    logic [3:0] code;
    logic [2:0] s;
    logic [127:0] va,vb,vc,expected;
    logic [511:0] acc,expected_wide;
    if (!$value$plusargs("VECTORS=%s",path)) `uvm_fatal("INPUT","missing file")
    fd=$fopen(path,"r"); if (!fd) `uvm_fatal("INPUT",path)
    rst_n=0; vi=0; a=0; b=0; c=0; bias=0; op=0; shift=0;
    repeat (3) @(negedge clk);
    rst_n=1;
    while (1) begin
      fields=$fscanf(fd,"%h %h %h %h %h %h %h %h",code,s,va,vb,vc,acc,expected_wide,expected);
      if (fields!=8) break;
      {op,shift,a,b,c,bias}={code,s,va,vb,vc,acc}; vi=1;
      @(posedge clk); #1;
      if ({vo,result,wide}!=={1'b1,expected,expected_wide}) begin
        if (bad<4) `uvm_error("ONNX_VALUE",$sformatf("row=%0d opcode=%0d expected=%h observed=%h",n,op,expected,result))
        bad++;
      end
      n++; @(negedge clk);
    end
    $fclose(fd);
    if (n!=2573 || bad) `uvm_fatal("ONNX_ROWS",$sformatf("vectors=%0d errors=%0d",n,bad))
    `uvm_info("NEW_UVM_PASS",$sformatf("vectors=%0d lanes=%0d",n,16*n),UVM_LOW)
  endtask
endinterface

module tb_onnx_vxm;
  import uvm_pkg::*;
  bit clk;
  always #5 clk = ~clk;
  operator_if bus(clk);
  groq_vxm_slice dut(.clk(clk),.rst_n(bus.rst_n),.op_valid_i(bus.vi),.vxm_op_i(bus.op),
    .prec_mode_i(groq_pkg::PREC_INT8_RNE),.quant_shift_i(bus.shift),.use_accum_32b_i(1'b1),
    .stream_a_i(bus.a),.stream_b_i(bus.b),.stream_c_i(bus.c),.accum_32b_in_i(bus.bias),
    .stream_out_valid_o(bus.vo),.stream_out_data_o(bus.result),.accum_32b_out_o(bus.wide),
    .reduce_sum_scalar_o(),.reduce_max_scalar_o(),.vxm_comb_data_o(),.mul_gate_active_o(),.lut_gate_active_o());

  class onnx_vxm_test extends uvm_test;
    `uvm_component_utils(onnx_vxm_test)
    virtual operator_if vif;
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction
    task run_phase(uvm_phase phase);
      phase.raise_objection(this);
      if (!uvm_config_db#(virtual operator_if)::get(this, "", "bus", vif))
        `uvm_fatal("CONFIG", "operator interface missing")
      vif.exercise();
      phase.drop_objection(this);
    endtask
  endclass
  initial begin
    uvm_config_db#(virtual operator_if)::set(null, "*", "bus", bus);
    run_test();
  end
endmodule
