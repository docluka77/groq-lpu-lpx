`timescale 1ns/1ps
`include "uvm_macros.svh"
interface pin_if(input logic clk);
 bit rst_n,rx;bit [127:0] data;bit [15:0] ts,flight;bit [7:0] crc;
 logic bad,release_pin;logic [63:0] tm;logic [7:0][15:0] ev;logic [7:0][15:0][127:0] ed;
endinterface
package gpin_pkg;
 import uvm_pkg::*;
 class pin_test extends uvm_test;
  `uvm_component_utils(pin_test)
  virtual pin_if v; bit [127:0] due[int],stream[int];int accepted,released,delivered,rejected;
  function new(string name,uvm_component parent);super.new(name,parent);endfunction
  function automatic bit [7:0] crc8(bit [127:0] w,bit [15:0] ts);
   bit [143:0] vector={ts,w};bit [7:0] c=8'hff;bit fb;
   for(int oct=0;oct<18;oct++) for(int b=7;b>=0;b--) begin
    fb=c[7]^vector[8*oct+b];c=c<<1;if(fb)c^=8'h07;
   end
   return c;
  endfunction
  task tick(bit wrong=0);
   int t;bit [127:0] want;
   #1;t=int'(v.tm);
   if(v.bad!==wrong) `uvm_fatal("CRC_PIN",$sformatf("time=%0d bad=%b expected=%b",t,v.bad,wrong))
   if(v.release_pin!==(due.exists(t)!=0)) `uvm_fatal("DESKEW",$sformatf("time=%0d expected=%0d got=%b sent=%0d released=%0d",t,due.exists(t),v.release_pin,accepted,released))
   if(due.exists(t)) begin stream[t+2]=due[t];due.delete(t);released++;end
   if(v.ev[1][0]!==(stream.exists(t)!=0)) `uvm_fatal("STREAM_VALID",$sformatf("t=%0d got=%b expected=%d",t,v.ev[1][0],stream.exists(t)))
   if(stream.exists(t)) begin want=stream[t];stream.delete(t);
    if(v.ed[1][0]!==want) `uvm_fatal("STREAM_DATA",$sformatf("t=%d exp=%h got=%h",t,want,v.ed[1][0]))
    delivered++;
   end
   @(negedge v.clk);
  endtask
  task send(bit [127:0] w,int target,int flip=-1);
   v.rx=1;v.data=w;v.ts=target-v.flight;v.crc=crc8(w,v.ts);
   if(flip<0) begin due[target]=w;accepted++;end
   else begin
    if(flip<128) v.data[flip]=~v.data[flip];else if(flip<144) v.ts[flip-128]=~v.ts[flip-128];else v.crc[flip-144]=~v.crc[flip-144];rejected++;
   end
   tick(flip>=0);v.rx=0;
  endtask
  task run_phase(uvm_phase phase);
   string mode;int now;bit [127:0] word_data;
   phase.raise_objection(this);
   if(!uvm_config_db#(virtual pin_if)::get(this,"","vif",v) || !$value$plusargs("MODE=%s",mode)) `uvm_fatal("CFG","vif/mode")
   v.flight=(mode=="crc")?5:24;repeat(4) @(negedge v.clk);v.rst_n=1;repeat(32) tick();
   if(mode=="ontime") begin
    // No free buffer is needed to release a frame due on the arrival edge.
    // Keep every slot live during the first burst and check the fabric too.
    now=int'(v.tm);
    for (int i=0;i<4;i++) send(128'hfee000+i,now+16+i);
    repeat(8) send({$urandom,$urandom,$urandom,$urandom},int'(v.tm));
    repeat(12) tick();
    for(int b=0;b<128;b++) begin
     send(128'd1 << b,int'(v.tm),b);
     send(128'd1 << b,int'(v.tm));
    end
   end else if(mode=="holes") begin
    for(int group=0;group<16;group++) begin
     now=int'(v.tm);send(128'h1234+group,now+20);
     for(int n=1;n<=4;n++) begin send(128'hdead0000+group*8+n,int'(v.tm)+2);repeat(2) tick();end
     repeat(12) tick();
    end
   end else if(mode=="capacity") begin
    // Four live slots. Once full, accept a new frame on the exact edge
    // that releases the oldest one. Cross the 16-bit timestamp rollover during the burst.
    repeat(65504) tick();
    for(int group=0;group<16;group++) begin
     for(int i=0;i<24;i++) send({32'hc2c,32'(group),32'hbead,32'(i)},int'(v.tm)+4);
     repeat(8) tick();
    end
   end else begin
    for(int b=0;b<152;b++) begin
     word_data=128'd1<<(b%128);send(word_data,int'(v.tm)+3,b);
     for(int inv=0;inv<2;inv++) begin send(inv?~word_data:word_data,int'(v.tm)+3);repeat(5) tick();end
    end
   end
   repeat(8) tick();
   if(accepted!=released || released!=delivered || due.num() || stream.num()) `uvm_fatal("COUNTS","undelivered")
   `uvm_info("NEW_UVM_PASS",$sformatf("mode=%s accepted=%0d released=%0d delivered=%0d rejected=%0d",mode,accepted,released,delivered,rejected),UVM_NONE)
   phase.drop_objection(this);
  endtask
 endclass
endpackage
module tb_groq_c2c_pins;
 import uvm_pkg::*;import gpin_pkg::*;bit clk;always #5 clk=~clk;pin_if v(clk);
 groq_lpu_top dut(.clk(clk),.rst_n(v.rst_n),.icu_enable_i(1'b0),.imem_vliw_bundle_i('0),
 .ext_east_inject_en_i('0),.ext_east_inject_data_i('0),.ext_west_inject_en_i('0),.ext_west_inject_data_i('0),.ext_overwrite_allow_i(1'b0),
 .stream_valid_east_o(v.ev),.stream_data_east_o(v.ed),.host_mem_w_wr_en_i(1'b0),.host_mem_w_bank_i('0),.host_mem_w_addr_i('0),.host_mem_w_data_i('0),
 .host_mem_e_wr_en_i(1'b0),.host_mem_e_bank_i('0),.host_mem_e_addr_i('0),.host_mem_e_data_i('0),.mem_err_inject_en_i(1'b0),.mem_err_inject_mask_i('0),
 .local_chip_id_i('0),.expected_flight_cycles_i(v.flight),.realsync_ext_adj_en_i(1'b0),.realsync_ext_adj_val_i('0),
 .c2c_rx_valid_i(v.rx),.c2c_rx_data_i(v.data),.c2c_rx_tx_timestamp_i(v.ts),.c2c_rx_dst_chip_i('0),.c2c_rx_crc8_i(v.crc),
 .c2c_crc_err_o(v.bad),.realsync_aligned_time_o(v.tm),.deskew_release_valid_o(v.release_pin));
 initial begin uvm_config_db#(virtual pin_if)::set(null,"*","vif",v); run_test();end
endmodule
