// Raw 72-bit macro contract, independent of the controller's ECC policy.
// Check data only on valid reads. A partial byte mask applies immediately.
`timescale 1ns/1ps
module tb_sram_mask;
  bit clk, rst_n, ce_n, we_n, slp_n, ds_n, sd_n, repair_en, mbist_en;
  bit [8:0] bwe_n;
  bit [2:0] addr, repair_addr;
  bit [71:0] wdata;
  wire [71:0] rdata;
  wire [1:0] pwr_mode;
  wire rvalid, sram_ready, mbist_done, mbist_fail;
  groq_sram_macro_sp #(
`ifdef TEST_COMPACT
    .ASAP7_FULL_WORD_ONLY(1),
`endif
    .ADDR_W(3), .DEPTH(8)) dut (.*);
  int errors, checked;
  bit [71:0] expected;
  task automatic tick;
    #2 clk = 1;
    #2 clk = 0;
    #1;
  endtask
  initial begin
    slp_n = 1;
    ds_n = 1;
    sd_n = 1;
    addr = 3;
    repair_addr = 3;
    tick();
    rst_n = 1;
    for (int spare = 0; spare < 2; spare++) begin
      repair_en = spare[0];
      errors = 0;
      for (int mask = 0; mask < 512; mask++) begin
        we_n = 0;
        wdata = 72'ha5_5511_2211_4830_afd2;
        expected = wdata;
        bwe_n = 0;
        tick();
        wdata = ~wdata;
        bwe_n = mask[8:0];
`ifdef TEST_COMPACT
`ifndef SYNTHESIS
        if (!$test$plusargs("illegal")) bwe_n = mask[0] ? '1 : '0;
`endif
        // A synthesized compact port must leave an unsupported write inert.
        if (bwe_n == 0) expected = wdata;
`else
        for (int b = 0; b < 9; b++)
          if (!bwe_n[b]) expected[8*b+:8] = wdata[8*b+:8];
`endif
        tick();
        we_n = 1;
        tick();
        if (rvalid !== 1 || rdata !== expected) begin
          if (errors == 0)
            $display("MASK_FIRST spare=%0d mask=%h expected=%h valid=%b got=%h",spare,bwe_n,expected,rvalid,rdata);
          errors++;
        end else checked++;
      end
      $display("MASK_RESULT spare=%0d errors=%0d total=512",spare,errors);
    end
    if (checked != 1024) $fatal(1,"mask readback failures=%0d",1024-checked);
    $display("MASK_PASS checked=%0d",checked);
    $finish;
  end
endmodule
