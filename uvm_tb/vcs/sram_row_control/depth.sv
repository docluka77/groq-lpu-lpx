// Interrupt every read in the same sweep. Build once for inferred memory
// and again with the external pair of 2048x39 ASAP7 behavioral models.
`timescale 1ns/1ps
module march_depth_case #(parameter int N = 8) (output bit finished);
  localparam int AW = N > 1 ? $clog2(N) : 1;
  localparam int BAD_RD = N + 2*(N-1);
  localparam int LAST = 11*N-1;
  localparam bit [71:0] MARK = 72'h80_0000_0000_0000_0000;
  bit clk, rst_n, ce_n, we_n, slp_n, ds_n, sd_n, repair_en, mbist_en;
  bit [8:0] bwe_n;
  bit [AW-1:0] addr, repair_addr;
  bit [71:0] wdata;
  wire [71:0] rdata;
  wire [1:0] pwr_mode;
  wire rvalid, sram_ready, mbist_done, mbist_fail;
  groq_sram_macro_sp #(
`ifdef TEST_COMPACT
    .ASAP7_FULL_WORD_ONLY(1),
`endif
    .ADDR_W(AW), .DEPTH(N)) dut (.*);
  int pauses;

  task automatic tick;
    #2 clk = 1;
    #1;
    if ({sram_ready,pwr_mode} !== {slp_n && ds_n, !ds_n ? 2'd2 : !slp_n ? 2'd1 : 2'd0})
      $fatal(1,"depth=%0d power",N);
    #1 clk = 0;
    #1;
  endtask

  task automatic sweep(input bit corrupt, input int abort_mode);
    bit rd, failed;
    int phase;
    bit [71:0] sample;
    mbist_en = 0;
    repair_en = 0;
    repair_addr = AW'(N-1);
    addr = repair_addr;
    wdata = MARK;
    tick();
    if ({rvalid,mbist_fail,mbist_done} !== 3'b000) $fatal(1,"depth=%0d idle",N);
    mbist_en = 1;
    for (int i = 0; i <= LAST; i++) begin
      // A clean sweep always remaps the final row. A faulty sweep only
      // redirects M0, leaving a high bit set in the physical final row.
      repair_en = !corrupt || i < N;
      tick();
      rd = i >= N && ((i-N)%2 == 0);
      failed = corrupt && i > BAD_RD;
      if ({rvalid,mbist_fail,mbist_done} !== {rd,failed,i==LAST})
        $fatal(1,"depth=%0d step=%0d corrupt=%b status=%b expected=%b",
               N,i,corrupt,{rvalid,mbist_fail,mbist_done},{rd,failed,i==LAST});
      if (rd) begin
        phase = (i-N)/(2*N);
        sample = (corrupt && i == BAD_RD) ? MARK : {72{phase[0]}};
        if (rdata !== sample) $fatal(1,"depth=%0d step=%0d read=%h expected=%h",N,i,rdata,sample);
        // Switch retention modes without waking. The second clamped edge
        // must not replace the captured comparison with a verdict on zero.
        for (int mode = 0; mode < 2; mode++) begin
          slp_n = mode[0];
          ds_n = ~mode[0];
          tick();
          if ({rdata,rvalid,mbist_fail,mbist_done} !== {72'd0,1'b0,failed,1'b0})
            $fatal(1,"depth=%0d step=%0d retention",N,i);
        end
        if (abort_mode != 0 && i == BAD_RD) begin
          if (abort_mode == 1) mbist_en = 0;
          else begin
            rst_n = 0;
            #1;
            if ({mbist_fail,mbist_done,rvalid,rdata} !== '0) $fatal(1,"depth=%0d reset",N);
          end
          tick();
          slp_n = 1;
          ds_n = 1;
          rst_n = 1;
          // Resume immediately under March ownership. No functional beat
          // may clear an erroneously preserved comparison before this step.
          mbist_en = 1;
          repair_en = 0;
          tick();
          if ({mbist_done,mbist_fail,rvalid} !== 3'b000) $fatal(1,"depth=%0d abort",N);
          return;
        end
        slp_n = 1;
        ds_n = 1;
        if (!abort_mode) pauses++;
      end
    end
    if (abort_mode != 0) $fatal(1,"depth=%0d missing abort",N);
  endtask

  initial begin
    sd_n = 1;
    slp_n = 1;
    ds_n = 1;
    tick();
    rst_n = 1;
    sweep(1,1);
    sweep(1,2);
    sweep(0,0);
    sweep(1,0);
    if (pauses != 10*N) $fatal(1,"depth=%0d missing comparisons",N);
    $display("MARCH_DEPTH_PASS rows=%0d completed=2 paused=%0d aborted=2",N,pauses);
    finished = 1;
  end
endmodule

module tb_march_depth;
  wire [5:0] done;
  march_depth_case #(1) d1(done[0]);
  march_depth_case #(7) d7(done[1]);
  march_depth_case #(8) d8(done[2]);
  march_depth_case #(256) d256(done[3]);
  march_depth_case #(1024) d1024(done[4]);
  march_depth_case #(2048) d2048(done[5]);
  initial begin
    wait (&done);
    $display("MARCH_DEPTH_COMPLETE");
    $finish;
  end
  initial #1000000 $fatal(1,"timeout %b",done);
endmodule
