`timescale 1ns/1ps
`include "uvm_macros.svh"
interface groq_transport_if(input logic clk);
  logic rst_n,overwrite,fault,sticky;
  logic [7:0][15:0] ein,win,ev,wv;
  logic [7:0][15:0][127:0] edata,wdata,eout,wout;
endinterface
package transport_tests;
  import uvm_pkg::*;
  class transport_test extends uvm_test;
    `uvm_component_utils(transport_test)
    virtual groq_transport_if v;
    int comparisons,conflicts;
    function new(string name,uvm_component parent); super.new(name,parent); endfunction
    task reset_lpu();
      @(negedge v.clk); v.rst_n=0; v.ein=0; v.win=0; v.edata=0; v.wdata=0; v.overwrite=0;
      repeat(2) @(negedge v.clk);
      if({v.ev,v.wv,v.fault,v.sticky} !== '0) `uvm_fatal("RESET","fabric did not clear")
      v.rst_n=1;
    endtask
    function automatic bit launched(int t,int lane,bit west,string mode);
      return t>=0 && t<128 && (mode!="bubbles" || (t+lane+west)%4!=0);
    endfunction
    function automatic bit [127:0] pattern(int t,int lane,bit west,string mode);
      bit [127:0] w;
      w=128'b1<<((t+7*lane+37*west)%128);
      return (mode=="inverse")?~w:w;
    endfunction
    task traverse(string mode);
      bit ve,vw;
      logic [127:0] got;
      int te,tw;
      for(int t=0;t<136;t++) begin
        @(negedge v.clk); v.ein=0; v.win=0;
        for(int c=0;c<16;c++) begin
          v.ein[0][c]=launched(t,c,0,mode); v.edata[0][c]=pattern(t,c,0,mode);
          v.win[7][c]=launched(t,c,1,mode); v.wdata[7][c]=pattern(t,c,1,mode);
        end
        @(posedge v.clk); #1;
        if({v.fault,v.sticky}!==0) `uvm_fatal("COLLISION","disjoint boundary streams collided")
        for(int h=0;h<8;h++) for(int c=0;c<16;c++) begin
          te=t-h+1; tw=t-(7-h)+1;
          ve=(h>0)&&launched(te,c,0,mode); vw=(h<7)&&launched(tw,c,1,mode);
          if(v.ev[h][c]!==ve || v.wv[h][c]!==vw) `uvm_fatal("ARRIVAL",$sformatf("cycle=%0d hop=%0d channel=%0d",t,h,c))
          if(ve) begin
            got=v.eout[h][c];
            if($test$plusargs("CHECKER_FLIP") && h==5 && c==11 && t==90) got[109]=~got[109];
            if(got!==pattern(te,c,0,mode)) `uvm_fatal("EAST_DATA",$sformatf("launch=%0d hop=%0d chan=%0d xor=%h",te,h,c,got^pattern(te,c,0,mode)))
            comparisons++;
          end
          if(vw) begin
            if(v.wout[h][c]!==pattern(tw,c,1,mode)) `uvm_fatal("WEST_DATA",$sformatf("launch=%0d hop=%0d chan=%0d",tw,h,c))
            comparisons++;
          end
        end
      end
      if(comparisons!=((mode=="bubbles")?21504:28672)) `uvm_fatal("COUNT","incomplete traversal")
    endtask
    task check_collision(int c,bit west,bit allow_overwrite);
      bit [127:0] first,second;
      first={$urandom,$urandom,$urandom,$urandom}; second=~first;
      reset_lpu();
      @(negedge v.clk); v.overwrite=allow_overwrite;
      if(west) begin v.win[7][c]=1; v.wdata[7][c]=first; end
      else begin v.ein[0][c]=1; v.edata[0][c]=first; end
      @(negedge v.clk); v.ein=0; v.win=0;
      if(west) begin
        if(v.wv[6][c]!==1 || v.wout[6][c]!==first) `uvm_fatal("SETUP","missing west token")
        v.win[6][c]=1; v.wdata[6][c]=second;
      end else begin
        if(v.ev[1][c]!==1 || v.eout[1][c]!==first) `uvm_fatal("SETUP","missing east token")
        v.ein[1][c]=1; v.edata[1][c]=second;
      end
      #1;
      if(v.fault!==!allow_overwrite || v.sticky!==0) `uvm_fatal("FAULT","combinational collision policy")
      @(negedge v.clk); v.ein=0; v.win=0; #1;
      if(v.fault!==0 || v.sticky!==!allow_overwrite) `uvm_fatal("S`Y","latched collision policy")
      if(west) begin
        if(v.wv[5][c]!==1 || v.wout[5][c]!==second) `uvm_fatal("REPLACE","west replacement")
      end else if(v.ev[2][c]!==1 || v.eout[2][c]!==second) `uvm_fatal("REPLACE","east replacement")
      conflicts++;
    endtask
    task run_phase(uvm_phase phase);
      string mode;
      phase.raise_objection(this);
      if(!uvm_config_db#(virtual groq_transport_if)::get(this,"","vif",v) || !$value$plusargs("MODE=%s",mode)) `uvm_fatal("CONFIG","vif or MODE")
      reset_lpu();
      if(mode=="collision") begin
        for(int c=0;c<16;c++) for(int d=0;d<2;d++) for(int a=0;a<2;a++) check_collision(c,d,a);
        if(conflicts!=64) `uvm_fatal("COUNT","incomplete collision cases")
      end else if(mode=="walk" || mode=="inverse" || mode=="bubbles") traverse(mode);
      else `uvm_fatal("CONFIG",mode)
      `uvm_info("NEW_UVM_PASS",$sformatf("mode=%s word_hops=%0d collision_cases=%0d",mode,comparisons,conflicts),UVM_NONE)
      phase.drop_objection(this);
    endtask
  endclass
endpackage
module tb_groq_transport;
  import uvm_pkg::*; import transport_tests::*;
  bit clk; always #5 clk=~clk;
  groq_transport_if v(clk);
  groq_lpu_top dut(.clk(clk),.rst_n(v.rst_n),.icu_enable_i(1'b0),.imem_vliw_bundle_i('0),
    .ext_east_inject_en_i(v.ein),.ext_east_inject_data_i(v.edata),.ext_west_inject_en_i(v.win),.ext_west_inject_data_i(v.wdata),
    .ext_overwrite_allow_i(v.overwrite),.stream_valid_east_o(v.ev),.stream_valid_west_o(v.wv),
    .stream_data_east_o(v.eout),.stream_data_west_o(v.wout),.collision_fault_o(v.fault),.collision_sticky_o(v.sticky),
    .host_mem_w_wr_en_i(1'b0),.host_mem_w_bank_i('0),.host_mem_w_addr_i('0),.host_mem_w_data_i('0),
    .host_mem_e_wr_en_i(1'b0),.host_mem_e_bank_i('0),.host_mem_e_addr_i('0),.host_mem_e_data_i('0),
    .mem_err_inject_en_i(1'b0),.mem_err_inject_mask_i('0),.local_chip_id_i('0),.expected_flight_cycles_i(16'd5),
    .realsync_ext_adj_en_i(1'b0),.realsync_ext_adj_val_i('0),.c2c_rx_valid_i(1'b0),.c2c_rx_data_i('0),
    .c2c_rx_tx_timestamp_i('0),.c2c_rx_dst_chip_i('0),.c2c_rx_crc8_i('0));
  initial begin uvm_config_db#(virtual groq_transport_if)::set(null,"*","vif",v); run_test(); end
endmodule
