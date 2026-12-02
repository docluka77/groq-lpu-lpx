`timescale 1ns/1ps
`include "uvm_macros.svh"
interface operator_if(input logic clk);
  import uvm_pkg::*;
  import groq_pkg::*;
  logic rst_n, vi, vo, use_acc;
  logic [3:0] op, prec;
  logic [2:0] shift;
  logic [127:0] a, b, c, result;
  logic [511:0] acc, full;
  logic signed [15:0] sum;
  logic signed [7:0] maximum;

  function automatic int clip8(int x);
    return x < -128 ? -128 : (x > 127 ? 127 : x);
  endfunction
  task automatic exercise();
    int ops[10] = '{VXM_ADD,VXM_SUB,VXM_MUL,VXM_FMA,VXM_MAX_ELEM,VXM_MIN_ELEM,
                    VXM_RELU,VXM_REDUCE_SUM,VXM_REDUCE_MAX,VXM_QUANT_SCALE};
    int x[16], y[16], z[16], bias[16];
    int key, total, largest, wide, clipped, count, bad, limit;
    longint signed scaled, denom, floor_q, remainder;
    logic [127:0] expected;
    logic [511:0] expected_full;
    rst_n=0; vi=0; a=0; b=0; c=0; acc=0; op=0; prec=0; shift=0; use_acc=0;
    repeat (3) @(negedge clk);
    rst_n=1;
    foreach (ops[k]) begin
      op=ops[k];
      limit=(op==VXM_QUANT_SCALE) ? 256 : 4096;
      for (int beat=0; beat<limit; beat++) begin
        vi=1; total=0; largest=-128; use_acc=beat[0];
        prec=beat[3] ? PREC_INT8_RNE : PREC_INT8;
        shift=beat[2:0];
        for (int lane=0; lane<16; lane++) begin
          // The odd multiplier permutes the complete 16-bit domain.
          key=(((beat*16+lane)*40503)+7919) & 65535;
          x[lane]=(key >> 8)-128; y[lane]=(key & 255)-128;
          z[lane]=((key*51+37) & 255)-128;
          bias[lane]=((key*37) % 100003)-50001;
          if (op==VXM_QUANT_SCALE) begin
            use_acc=beat[4];
            case (lane)
              0: bias[lane]=32'sh7fffffff;
              1: bias[lane]=32'sh80000000;
              default: bias[lane]=(((lane-8)*3 + (beat>>5)) <<< shift)
                         + ((1 <<< shift)/2) + (beat[6:5]%3)-1;
            endcase
          end
          a[lane*8+:8]=x[lane]; b[lane*8+:8]=y[lane]; c[lane*8+:8]=z[lane];
          acc[lane*32+:32]=bias[lane];
          total+=x[lane]; if (x[lane]>largest) largest=x[lane];
        end
        for (int lane=0; lane<16; lane++) begin
          case (op)
            VXM_ADD: wide=x[lane]+y[lane];
            VXM_SUB: wide=x[lane]-y[lane];
            VXM_MUL: wide=x[lane]*y[lane];
            VXM_FMA: wide=x[lane]*y[lane]+(use_acc ? bias[lane] : z[lane]);
            VXM_MAX_ELEM: wide=x[lane]>y[lane] ? x[lane] : y[lane];
            VXM_MIN_ELEM: wide=x[lane]<y[lane] ? x[lane] : y[lane];
            VXM_RELU: wide=x[lane]>0 ? x[lane] : 0;
            VXM_REDUCE_SUM: wide=total;
            VXM_REDUCE_MAX: wide=largest;
            default: wide=use_acc ? bias[lane] : x[lane];
          endcase
          clipped=clip8(wide);
          if (op==VXM_QUANT_SCALE) begin
            scaled=wide; denom=64'sd1 <<< shift;
            floor_q=scaled/denom;
            if (scaled<0 && scaled%denom!=0) floor_q--;
            remainder=scaled-floor_q*denom;
            if (2*remainder>denom || (2*remainder==denom && (prec==PREC_INT8 || floor_q[0])))
              floor_q++;
            clipped=clip8(int'(floor_q));
          end
          expected[lane*8+:8]=clipped;
          expected_full[lane*32+:32]=wide;
        end
        if ($test$plusargs("FLIP") && k==0 && beat==0) expected[0]=~expected[0];
        @(posedge clk); #1;
        if (vo!==1'b1 || result!==expected || full!==expected_full ||
            $signed(sum)!==total || $signed(maximum)!==largest) begin
          if (bad<3) `uvm_error("VXM_VALUE",$sformatf("op=%0d beat=%0d want=%h got=%h wide_want=%h wide_got=%h",op,beat,expected,result,expected_full,full))
          bad++;
        end
        count++; @(negedge clk);
      end
      $display("VXM_CHECK op=%0d vectors=%0d lane_results=%0d",op,limit,16*limit);
    end
    vi=0; @(posedge clk); #1;
    if (vo !== 1'b0 || count!=37120 || bad) `uvm_fatal("VXM_SUMMARY",$sformatf("vectors=%0d errors=%0d",count,bad))
    `uvm_info("NEW_UVM_PASS",$sformatf("vectors=%0d lane_results=%0d",count,16*count),UVM_LOW)
  endtask
endinterface

module tb_vxm_arithmetic;
  import uvm_pkg::*;
  bit clk;
  always #5 clk = ~clk;
  operator_if bus(clk);
  groq_vxm_slice dut(.clk(clk), .rst_n(bus.rst_n), .op_valid_i(bus.vi), .vxm_op_i(bus.op),
    .prec_mode_i(bus.prec), .quant_shift_i(bus.shift), .use_accum_32b_i(bus.use_acc),
    .stream_a_i(bus.a), .stream_b_i(bus.b), .stream_c_i(bus.c), .accum_32b_in_i(bus.acc),
    .stream_out_valid_o(bus.vo), .stream_out_data_o(bus.result), .accum_32b_out_o(bus.full),
    .reduce_sum_scalar_o(bus.sum), .reduce_max_scalar_o(bus.maximum), .vxm_comb_data_o(),
    .mul_gate_active_o(), .lut_gate_active_o());

  class vxm_arithmetic_test extends uvm_test;
    `uvm_component_utils(vxm_arithmetic_test)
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
