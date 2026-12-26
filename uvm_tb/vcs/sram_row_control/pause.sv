// Hold the check across a read/compare boundary. A powered-down
// periphery displays zero, but a completed read still has to be checked.
`timescale 1ns/1ps
module tb_march_pause;
  bit clk, rst_n, ce_n, we_n, slp_n, ds_n, sd_n, repair_en, mbist_en;
  bit [8:0] bwe_n;
  bit [2:0] addr, repair_addr;
  bit [71:0] wdata;
  wire [71:0] rdata;
  wire [1:0] pwr_mode;
  wire rvalid, sram_ready, mbist_done, mbist_fail;
  groq_sram_macro_sp #(.ADDR_W(3), .DEPTH(8)) dut (.*);
  int passes, corrupt, interrupted;
  task automatic tick;
    #3 clk = 1;
    #1;
    if ({sram_ready,pwr_mode} !== {slp_n && ds_n, !ds_n ? 2'd2 : !slp_n ? 2'd1 : 2'd0})
      $fatal(1,"unexpected power state");
    #1 clk = 0;
    #1;
  endtask
  // Inject a mismatch by temporarily redirecting the M0 write to
  // a spare. Row 3 then still holds the nonzero word when M1 reads it.
  task automatic run_march(input int pause_at, mode, input bit inject);
    bit pending_fail;
    int pass_id;
    logic [71:0] expected;
    mbist_en = 0;
    repair_en = 0;
    repair_addr = 3;
    addr = 3;
    we_n = 0;
    ce_n = 0;
    wdata = 72'h80_0000_0000_0000_0000;
    tick();
    if ({mbist_done,mbist_fail} !== 2'b00) $fatal(1,"restart");
    mbist_en = 1;
    pending_fail = 0;
    for (int beat = 0; beat < 88; beat++) begin
      repair_en = inject && beat < 8;
      tick();
      if (inject && beat == 15) pending_fail = 1;
      if (mbist_done !== (beat == 87) || mbist_fail !== pending_fail)
        $fatal(1,"beat=%0d paused_after=%0d mode=%0d injected=%0d expected fail=%b got fail=%b done=%b",
               beat,pause_at,mode,inject,pending_fail,mbist_fail,mbist_done);
      if (rvalid !== ((beat >= 8) && !beat[0])) $fatal(1,"rvalid beat %0d",beat);
      if (rvalid) begin
        pass_id = (beat - 8) / 16;
        expected = (inject && beat == 14) ? wdata : {72{pass_id[0]}};
        if (rdata !== expected) $fatal(1,"read beat=%0d expected=%h got=%h",beat,expected,rdata);
      end
      if (beat == pause_at) begin
        slp_n = mode != 1;
        ds_n = mode != 2;
        repeat (1 + (beat % 3)) begin
          tick();
          if ({rdata,rvalid,mbist_done,mbist_fail} !== {72'd0,1'b0,1'b0,pending_fail})
            $fatal(1,"clamp and sticky status while paused at %0d",beat);
        end
        slp_n = 1;
        ds_n = 1;
        interrupted++;
      end
    end
    passes++;
    if (inject) corrupt++;
  endtask

  initial begin
    slp_n = 1; ds_n = 1; sd_n = 1;
    tick();
    rst_n = 1;
    run_march(-1,0,0);
    run_march(-1,0,1);
    // Interrupt every read in every compare sweep with each retention mode.
    for (int mode = 1; mode <= 2; mode++) begin
      for (int n = 8; n < 88; n += 2) begin
        run_march(n,mode,0);
        run_march(n,mode,1);
      end
    end
    if (passes != 162 || corrupt != 81 || interrupted != 160) $fatal(1,"coverage");
    $display("MARCH_PAUSE_PASS completed=%0d injected=%0d paused=%0d",passes,corrupt,interrupted);
    $finish;
  end
endmodule
