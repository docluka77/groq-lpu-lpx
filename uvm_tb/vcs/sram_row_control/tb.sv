// Black-box, cycle-exact check of the 8x72 synthesized FF-array configuration.
`timescale 1ns/1ps
module tb_sram_row_control;
  bit clk, rst_n, ce_n, we_n, slp_n, ds_n, sd_n, repair_en;
  logic mbist_en;
  bit [8:0] bwe_n;
  bit [2:0] addr, repair_addr;
  bit [71:0] wdata;
  wire [71:0] rdata;
  wire [1:0] pwr_mode;
  wire rvalid, sram_ready, mbist_done, mbist_fail;
  groq_sram_macro_sp #(.ADDR_W(3), .DEPTH(8)) dut (.*);

  // Slot 8 models the one shared spare. Track known bytes independently so
  // no read can pass by matching two uninitialized words.
  bit [71:0] image [0:8], held, last_read;
  bit [8:0] known [0:8];
  bit failed;
  int unsigned beat, cycles, reads, writes, completions;
  typedef enum {IDLE, RD, WR} op_t;
  localparam int LAST = 8 + 5*16;  // w0, then five read/compare sweeps

  task automatic tick;
    op_t op;
    int unsigned row, pass_id;
    bit [71:0] data;
    bit [8:0] mask;
    bit [1:0] mode;
    mode = !sd_n ? 3 : !ds_n ? 2 : !slp_n ? 1 : 0;
    op = IDLE;
    row = int'(addr);
    data = wdata;
    mask = ~bwe_n;
    if (!rst_n || !mbist_en) begin
      beat = 0;
      failed = 0;
    end
    if (!rst_n || !sd_n) begin
      image[8] = '0;
      known[8] = '1;
    end
    if (!rst_n || mode != 0) begin
      held = '0;
    end else if (!mbist_en) begin
      if (!ce_n) op = we_n ? RD : WR;
    end else if (beat < LAST) begin
      // Derive the March command directly from the active cycle number.
      // M1/M2 ascend, M3/M4 descend, M5 ascends with no writeback.
      mask = '1;
      if (beat < 8) begin
        row = beat;
        op = WR;
        data = '0;
      end else begin
        pass_id = (beat-8)/16;
        row = ((beat-8)/2) % 8;
        if (pass_id == 2 || pass_id == 3) row = 7-row;
        if (!beat[0]) op = RD;
        else begin
          if (last_read != {72{pass_id[0]}}) failed = 1;
          if (pass_id < 4) op = WR;
          data = {72{~pass_id[0]}};
        end
      end
      beat++;
      if (beat == LAST) completions++;
    end
    if (repair_en && row == int'(repair_addr)) row = 8;
    if (op == RD) begin
      if (!(&known[row])) $fatal(1, "reference read of unknown row %0d", row);
      held = image[row];
      last_read = image[row];  // Preserved when the output is clamped.
      reads++;
    end else if (op == WR) begin
      for (int b = 0; b < 9; b++)
        if (mask[b]) image[row][8*b+:8] = data[8*b+:8];
      known[row] |= mask;
      writes++;
    end

    #3 clk = 1;
    #1 cycles++;
    if ({pwr_mode,sram_ready,rvalid,mbist_done,mbist_fail,rdata} !==
        {mode,(mode==0),(op==RD),(beat==LAST),failed,held})
      $fatal(1, "cycle=%0d beat=%0d row=%0d mode/ready/valid/done/fail/data got %b/%b/%b/%b/%b/%h expected %b/%b/%b/%b/%b/%h",
             cycles,beat,row,pwr_mode,sram_ready,rvalid,mbist_done,mbist_fail,rdata,
             mode,mode==0,op==RD,beat==LAST,failed,held);
    #1 clk = 0;
    #1;
  endtask

  task automatic march(input int n);
    mbist_en = 1;
    ce_n = 0;
    repeat (n) begin
      // Competing functional reads and writes must never win, even at DONE.
      we_n = beat[0];
      addr = ~beat[2:0];
      wdata = '1;
      bwe_n = beat[1] ? '1 : '0;
      tick();
    end
  endtask

  task automatic audit_rows;
    mbist_en = 0;
    repair_en = 0;
    ce_n = 0;
    we_n = 1;
    for (int i = 0; i < 8; i++) begin
      addr = i[2:0];
      tick();
    end
    repair_en = 1;
    addr = repair_addr;
    tick();
  endtask

  initial begin
    mbist_en = 0;
    slp_n = 1; ds_n = 1; sd_n = 1; repair_addr = 3;
    tick();
    rst_n = 1;
    for (int i = 0; i < 8; i++) begin
      addr = i[2:0];
      wdata = 72'hA5_1234_5678_89AB_CDEF ^ 72'(i);
      tick();
    end
    // Neither master may write when port ownership is unknown. On the
    // first March step both could otherwise drive the same row and data.
    for (int i = 0; i < 2; i++) begin
      addr = 0;
      we_n = 0;
      wdata = '0;
      mbist_en = i ? 1'bz : 1'bx;
      #3 clk = 1;
      #1;
      if (rvalid !== 1'b0) $fatal(1, "read on unknown MBIST owner");
      #1 clk = 0;
      #1;
      mbist_en = 0;
      we_n = 1;
      tick();
    end
    // Exercise every data/ECC mask on both physical storage choices.
    addr = repair_addr;
    for (int sel = 0; sel < 2; sel++) begin
      repair_en = sel[0];
      for (int m = 0; m < 512; m++) begin
        bwe_n = m[8:0];
        wdata = ~image[sel[0] ? 8 : 3];
        we_n = 0; tick();
        we_n = 1; tick();
      end
    end
    we_n = 0; bwe_n = '0; wdata = '1;
    tick();
    wdata = '0;
    ce_n = 1; tick(); ce_n = 0;
    slp_n = 0; tick();
    ds_n = 0; tick();
    slp_n = 1; ds_n = 1; audit_rows();
    sd_n = 0; tick(); sd_n = 1; audit_rows();

    // Every incomplete prefix is observable after cancelling MBIST, including
    // the write address order, unselected physical row and masked spare.
    for (int stop = 1; stop < LAST; stop++) begin
      repair_en = stop[0];
      march(stop);
      audit_rows();
    end
    march(4);
    slp_n = 0; march(2); slp_n = 1;
    ds_n = 0; march(2); ds_n = 1;
    march(LAST-4+2);
    if (failed) $fatal(1, "clean March failed");
    audit_rows();

    // Leave a nonzero physical row hidden behind the spare in M0. Switch
    // repair off before M1 so the mismatch is visible on row 3's compare.
    repair_en = 0; we_n = 0; bwe_n = '0; wdata = 72'h80_0000_0000_0000_0000;
    tick();
    repair_en = 1; march(8);
    repair_en = 0; march(8);
    if (!mbist_fail) $fatal(1, "repair switch missed");
    march(LAST-16+2);
    audit_rows();

    march(13);
    rst_n = 0;
    #1;
    if ({rdata,rvalid,mbist_done,mbist_fail} !== '0) $fatal(1, "async reset");
    tick();
    rst_n = 1;
    repair_en = 0;
    march(LAST);
    audit_rows();
    if (completions != 3) $fatal(1, "incomplete March coverage");
    $display("SRAM_ROW_CONTROL_PASS cycles=%0d reads=%0d writes=%0d masks=1024 cancelled=87 completed=%0d injected=1",
             cycles,reads,writes,completions);
    $finish;
  end
endmodule
