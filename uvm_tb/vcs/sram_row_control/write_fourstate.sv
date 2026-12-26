// Four-state, pin-only regression for the 8x72 FF implementation.
`timescale 1ns/1ps
module tb_sram_write_fourstate;
  logic clk = 0, rst_n = 0, mbist_en = 0;
  logic slp_n = 1, ds_n = 1, sd_n = 1;
  logic ce_n, we_n, repair_en;
  logic [2:0] addr, repair_addr;
  logic [8:0] bwe_n = '0;
  logic [71:0] wdata = '0;
  wire [71:0] rdata;
  wire [1:0] pwr_mode;
  wire rvalid, sram_ready, mbist_done, mbist_fail;
  groq_sram_macro_sp #(.ADDR_W(3), .DEPTH(8)) dut (.*);

  // Stimulus names the expected physical destination independently of the
  // DUT address mux. Slot 8 is the common spare behind every repair setting.
  localparam int IDLE = -1, RD = -2, SPARE = 8;
  logic [71:0] image [0:8], held;
  int unsigned cycles, reads, writes, audits;

  function automatic logic [71:0] merged(input int row);
    for (int i = 0; i < 72; i++)
      merged[i] = (image[row][i] === image[SPARE][i]) ? image[row][i] : 1'bx;
  endfunction

  task automatic beat(input logic ce, we, input logic [2:0] row,
                      input logic repair, input logic [2:0] bad,
                      input int action, input logic [71:0] expected = '0,
                      input bit [1:0] power = 0);
    ce_n = ce;
    we_n = we;
    addr = row;
    repair_en = repair;
    repair_addr = bad;
    if (!rst_n || power == 3) image[SPARE] = '0;
    if (!rst_n || power != 0) held = '0;
    if (action == RD) begin
      held = expected;
      reads++;
    end else if (action >= 0) begin
      for (int i = 0; i < 9; i++)
        if (bwe_n[i] === 1'b0) image[action][8*i+:8] = wdata[8*i+:8];
      writes++;
    end
    #3 clk = 1;
    #1 cycles++;
    if ({pwr_mode,sram_ready,rvalid,mbist_done,mbist_fail,rdata} !==
        {power,(power==0),(action==RD),2'b00,held})
      $fatal(1, "beat=%0d ce/we=%b%b row=%b repair=%b/%b mask=%b action=%0d got pwr/ready/v/d/f/data=%b/%b/%b/%b/%b/%h expected pwr/v/data=%b/%b/%h",
             cycles,ce,we,row,repair,bad,bwe_n,action,pwr_mode,sram_ready,
             rvalid,mbist_done,mbist_fail,rdata,power,action==RD,held);
    #1 clk = 0;
    #1;
  endtask

  task automatic audit_rows;
    for (int i = 0; i < 8; i++)
      beat(0,1,i[2:0],0,3'd5,RD,image[i]);
    beat(0,1,3'd2,1,3'd2,RD,image[SPARE]);
    audits++;
  endtask

  initial begin
    logic u;
    logic [2:0] maybe, miss;
    beat(0,0,5,1,5,IDLE);
    rst_n = 1;
    // Initialize all physical bytes before any read, including the ECC byte.
    for (int i = 0; i <= SPARE; i++) begin
      wdata = 72'h5a_0123_4567_89ab_cdef ^ {9{8'(i * 17)}};
      beat(0,0,i[2:0],i==SPARE,0,i);
    end
    audit_rows();

    for (int z = 0; z < 2; z++) begin
      u = z ? 1'bz : 1'bx;
      // Unknown repair hit merges reads bitwise, but writes the regular row.
      beat(0,1,5,u,5,RD,merged(5));
      wdata = ~image[5];
      beat(0,0,5,u,5,5);
      audit_rows();
      for (int k = 0; k < 3; k++) begin
        maybe = 3'd5;
        maybe[k] = u;
        miss = ~maybe;
        miss[k] = u;
        beat(0,1,5,1,maybe,RD,merged(5));
        beat(0,1,5,1,miss,RD,image[5]);
        wdata = ~image[5];
        beat(0,0,5,1,maybe,5);
        audit_rows();
        // An unknown array index cannot select any physical row.
        beat(0,1,maybe,1,5,RD,'x);
        wdata = 72'hc3_1122_3344_5566_7788;
        beat(0,0,maybe,1,5,IDLE);
        audit_rows();
      end

      for (int spare = 0; spare < 2; spare++) begin
        int dst;
        dst = spare ? SPARE : 5;
        wdata = ~image[dst];
        beat(u,0,5,spare[0],5,IDLE);
        beat(u,1,5,spare[0],5,IDLE);
        // A selected port with ambiguous WE takes the legacy read branch.
        beat(0,u,5,spare[0],5,RD,image[dst]);
        audit_rows();
        for (int b = 0; b < 9; b++) begin
          bwe_n = '0;
          bwe_n[b] = u;
          wdata = ~image[dst];
          beat(0,0,5,spare[0],5,dst);
          audit_rows();
        end
        // Retain X/Z data in an enabled byte, isolate it in the masked bytes.
        bwe_n = 9'h0ff;
        wdata = {72{u}};
        beat(0,0,5,spare[0],5,dst);
        audit_rows();
        bwe_n = '0;
        wdata = spare ? 72'h96_aabb_ccdd_eeff_0011 : 72'h69_0123_4567_89ab_cdef;
        beat(0,0,5,spare[0],5,dst);
        audit_rows();
      end
    end

    wdata = '1;
    slp_n = 0; beat(0,0,5,0,5,IDLE,'0,1);
    ds_n  = 0; beat(0,0,5,1,5,IDLE,'0,2);
    slp_n = 1; ds_n = 1;
    audit_rows();
    sd_n = 0; beat(0,0,5,1,5,IDLE,'0,3);
    sd_n = 1;
    audit_rows();
    beat(0,0,5,1,5,SPARE);
    rst_n = 0; beat(0,0,5,0,5,IDLE);
    rst_n = 1;
    audit_rows();
    $display("SRAM_WRITE_FOURSTATE_PASS cycles=%0d reads=%0d writes=%0d audits=%0d",cycles,reads,writes,audits);
    $finish;
  end
endmodule
