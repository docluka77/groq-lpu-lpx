`timescale 1ns/1ps
`include "uvm_macros.svh"
interface recovery_if(input logic clk);
  logic rst_n, retrain, send, ready, up, nack, active, wire_v, rx_v, fault, crc, ask, scramble;
  logic [1:0] idx, retry_idx;
  logic [3:0] seq_no, rx_seq;
  logic [127:0] payload, received, mask;
  logic [161:0] frame;
endinterface
package recovery_pkg;
  import uvm_pkg::*;
  class pcs_recovery_test extends uvm_test;
    `uvm_component_utils(pcs_recovery_test)
    virtual recovery_if v;
    function new(string name,uvm_component parent); super.new(name,parent); endfunction
    task run_phase(uvm_phase phase);
      logic [127:0] data[4];
      phase.raise_objection(this);
      if (!uvm_config_db#(virtual recovery_if)::get(this,"","vif",v))
        `uvm_fatal("CONFIG","missing PCS interface")
      for (int mode=0;mode<2;mode++) begin
        v.rst_n=0; v.retrain=0; v.send=0; v.nack=0; v.idx=0; v.fault=0; v.mask=0;
        v.payload=0; v.scramble=mode[0];
        repeat(3) @(negedge v.clk); v.rst_n=1;
        repeat(5) @(negedge v.clk);
        // Hold this payload across a NACK for an uninitialized slot.
        v.send=1; v.payload={$urandom,$urandom,$urandom,$urandom};
        v.nack=1; v.idx=3; #1;
        if ({v.up,v.ready,v.wire_v} !== 3'b100) `uvm_fatal("GRANT","bad idle NACK")
        for(int i=0;i<128;i++) begin
          @(negedge v.clk); v.nack=0; v.send=1;
          if(i!=0) v.payload={$urandom,$urandom,$urandom,$urandom};
          data[i%4]=v.payload; v.fault=1; v.mask=128'd1 << i; #1;
          if({v.ready,v.wire_v,v.seq_no} !== {2'b11,4'(i)})
            `uvm_fatal("SEQ",$sformatf("expected %0d got %0d",i%16,v.seq_no))
          if({v.rx_v,v.crc,v.ask,v.retry_idx} !== {3'b011,2'(i)})
            `uvm_fatal("DETECT","corruption not rejected")
          @(negedge v.clk); v.fault=0; v.send=0; v.nack=1; v.idx=2'(i); #1;
          if({v.ready,v.wire_v,v.rx_v,v.crc,v.ask,v.rx_seq,v.received} !==
             {5'b01100,4'(i),data[i%4]})
            `uvm_fatal("RETRY",$sformatf("mode=%0d index=%0d",mode,i))
        end
        for (int j=0;j<4;j++) begin
          @(negedge v.clk); v.nack=(j==0); v.idx=0; #1;
          if({v.ready,v.wire_v,v.rx_v,v.rx_seq,v.received} !== {3'b011,4'(12+j),data[j]})
            `uvm_fatal("BURST","four-entry Go-Back-N mismatch")
        end
        @(negedge v.clk); #1;
        if({v.ready,v.active,v.wire_v} !== 3'b100) `uvm_fatal("RELEASE","replay stuck")
        if ($test$plusargs("EPOCH")) begin
          // No raw replay of an old epoch, even when the peer sends a
          // late NACK for a valid position of the old four-entry history.
          for(int j=0;j<4;j++) begin
            @(negedge v.clk); v.retrain=1; v.nack=0; v.send=0;
            @(negedge v.clk); v.retrain=0;
            if(v.up!==0) `uvm_fatal("TRAIN","failed to leave ACTIVE")
            repeat(5) @(negedge v.clk);
            if(v.up!==1) `uvm_fatal("TRAIN","failed to reacquire")
            v.nack=1; v.idx=2'(j); #1;
            if({v.wire_v,v.rx_v,v.active}!==0)
              `uvm_fatal("STALE_REPLAY",$sformatf("slot=%0d data=%032h",j,v.received))
            @(negedge v.clk);v.nack=0;
            for(int k=0;k<4;k++) begin
              v.send=1;v.payload={$urandom,$urandom,$urandom,$urandom};#1;
              if({v.ready,v.wire_v,v.rx_v,v.received}!=={3'b111,v.payload})
                `uvm_fatal("POST_TRAIN","new data did not retire")
              @(negedge v.clk);
            end
            v.send=0;
          end
          `uvm_info("EPOCH","purged four slots, delivered sixteen fresh frames",UVM_NONE)
        end
      end
      `uvm_info("NEW_UVM_PASS","modes=2 faults=256 repairs=256 replay_burst=8",UVM_NONE)
      phase.drop_objection(this);
    endtask
  endclass
endpackage
module tb_pcs_recovery;
  import uvm_pkg::*; import recovery_pkg::*;
  bit clk; always #5 clk=~clk;
  recovery_if v(clk);
  groq_c2c_serdes_pcs dut(
    .clk(clk),.rst_n(v.rst_n),.link_enable_i(1'b1),.scramble_en_i(v.scramble),
    .rx_ts1_seen_i(1'b1),.rx_ts2_seen_i(1'b1),.deskew_done_i(1'b1),.retrain_req_i(v.retrain),
    .local_realsync_cnt_i('0),.rx_beacon_ts_i('0),.tx_flit_valid_i(v.send),
    .tx_flit_data_i(v.payload),.tx_dst_chip_i(4'd3),.tx_hop_cnt_i(4'd2),.tx_opcode_i(4'd4),
    .tx_ready_o(v.ready),.nack_req_i(v.nack),.nack_seq_i(v.idx),
    .phy_tx_valid_o(v.wire_v),.phy_tx_frame_o(v.frame),.tx_seq_num_o(v.seq_no),
    .link_up_o(v.up),.replay_active_o(v.active),.phy_rx_valid_i(v.wire_v),
    .phy_rx_frame_i(v.frame ^ {34'd0,(v.fault ? v.mask : 128'd0)}),
    .rx_flit_valid_o(v.rx_v),.rx_flit_data_o(v.received),.rx_seq_num_o(v.rx_seq),
    .rx_crc16_err_o(v.crc),.nack_req_o(v.ask),.nack_seq_o(v.retry_idx));
  initial begin
    uvm_config_db#(virtual recovery_if)::set(null,"*","vif",v);
    run_test();
  end
endmodule
