`timescale 1ns/1ps
// Standalone four-state VCS test: +incdir+rtl rtl/groq_icu_slice.sv
// rtl/groq_lpu_imem.sv uvm_tb/vcs/pc_row/tb.sv -top pc_row_tb
// Every step supplies the architecturally expected PC after that edge.
// The oracle reads an independent image by binary PC, never by DUT row.
module pc_row_tb;
  typedef logic [143:0] word_t;
  typedef logic [7:0][15:0] pcs_t;
  localparam logic [3:0] NOP = 0, DELAY = 1, SYNC = 2, NOTIFY = 3,
                         JUMP = 4, HALT = 6, LOOP_SET = 7, LOOP_DEC = 8;

  logic clk, rst_n, enable, wr_en;
  logic [7:0] notify_ext;
  logic [2:0] wr_slice, wr_addr;
  word_t wr_data;
  wire [7:0][143:0] fetched, issued;
  wire [7:0][15:0] pc, timer;
  wire [7:0][7:0] row;
  wire [7:0] oob, fetch_en, valid, halted, waiting;
  wire release_pulse;
  wire [15:0] release_count;

  groq_icu_slice #(.P_PC_ROW(1'b1)) u_icu (
    .clk(clk), .rst_n(rst_n), .icu_enable_i(enable),
    .imem_vliw_bundle_i(fetched), .imem_fetch_en_o(fetch_en),
    .pc_slice_o(pc), .pc_row_o(row),
    .slice_vliw_valid_o(valid), .slice_vliw_bundle_o(issued),
    .slice_nop_timer_o(timer), .slice_halted_o(halted),
    .slice_notify_ready_i(notify_ext), .barrier_waiting_o(waiting),
    .barrier_ready_mask_o(), .barrier_release_pulse_o(release_pulse),
    .barrier_release_cnt_o(release_count), .realsync_ext_adj_en_i(1'b0),
    .realsync_ext_adj_val_i(16'd0), .realsync_cycle_cnt_o(),
    .realsync_deskew_offset_o(), .realsync_aligned_time_o(),
    .realsync_drift_fault_o()
  );

  // The disabled row output is defined even before the first reset.
  // Check the original binary PC and issue stream with identical inputs.
  wire [7:0][7:0] binary_row;
  wire [7:0][15:0] binary_pc;
  wire [7:0][143:0] binary_issued;
  wire [7:0] binary_valid;
  groq_icu_slice u_binary (
    .clk(clk), .rst_n(rst_n), .icu_enable_i(enable),
    .imem_vliw_bundle_i(fetched), .imem_fetch_en_o(),
    .pc_slice_o(binary_pc), .pc_row_o(binary_row),
    .slice_vliw_valid_o(binary_valid), .slice_vliw_bundle_o(binary_issued),
    .slice_nop_timer_o(), .slice_halted_o(),
    .slice_notify_ready_i(notify_ext), .barrier_waiting_o(),
    .barrier_ready_mask_o(), .barrier_release_pulse_o(),
    .barrier_release_cnt_o(), .realsync_ext_adj_en_i(1'b0),
    .realsync_ext_adj_val_i(16'd0), .realsync_cycle_cnt_o(),
    .realsync_deskew_offset_o(), .realsync_aligned_time_o(),
    .realsync_drift_fault_o()
  );

  groq_lpu_imem #(.P_DEPTH(8), .P_PC_ROW(1'b1)) u_imem (
    .clk(clk), .rst_n(rst_n), .wr_en_i(wr_en), .wr_slice_i(wr_slice),
    .wr_addr_i(wr_addr), .wr_data_i(wr_data),
    .pc_slice_i(pc), .pc_row_i(row), .bundle_o(fetched), .pc_oob_o(oob)
  );

  word_t image [0:7][0:7]; // [address][slice]
  pcs_t expected_pc;
  logic [7:0] expected_halted, expected_wait;
  logic [15:0] expected_timer, expected_releases;
  bit expected_pulse;
  int unsigned edges, checks, writes, unknown_checks, fault_checks;
  string scenario;

  function automatic pcs_t lanes(input logic [15:0] a);
    return {8{a}};
  endfunction

  // Encode controls directly at the ISA bit positions. Keep independent
  // slice/address tags in the payload to catch cross-slice or stale reads.
  function automatic word_t ins(input int s, input int a, input logic [3:0] op,
                                 input logic [15:0] imm = 0,
                                 input logic [15:0] count = 0,
                                 input logic [7:0] mask = 0);
    return {4'(s), op, 40'h00000a_5c39, mask, count,
            40'h4b_2d81_f0ac, imm, 8'hd3, 4'(s), 4'(a)};
  endfunction

  task automatic check_state(input string side);
    word_t word_expected, issue_expected;
    logic [7:0] row_expected;
    logic [15:0] addr;
    bit fault, fetch_expected, valid_expected;
    #1;
    if (binary_row !== '0 || binary_pc !== pc || binary_valid !== valid ||
        binary_issued !== issued)
      $fatal(1,"%s %s edge=%0d binary/registered ICU mismatch",scenario,side,edges);
    if (release_pulse !== expected_pulse || release_count !== expected_releases)
      $fatal(1,"%s %s edge=%0d release pulse/count exp=%b/%0d got=%b/%0d",
             scenario,side,edges,expected_pulse,expected_releases,release_pulse,release_count);
    for (int s = 0; s < 8; s++) begin
      addr = expected_pc[s];
      fault = $isunknown(addr) || addr >= 16'd8;
      if (fault) begin
        fault_checks++;
        word_expected = {4'(s), 4'd6, 136'd0};
        row_expected = 8'd0;
      end else begin
        word_expected = image[addr][s];
        row_expected = 8'b1 << addr;
      end
      if (pc[s] !== addr || halted[s] !== expected_halted[s] ||
          waiting[s] !== expected_wait[s] || timer[s] !== expected_timer)
        $fatal(1,"%s %s edge=%0d s=%0d PC/halt/wait/timer exp=%b/%b/%b/%0d got=%b/%b/%b/%0d",
               scenario,side,edges,s,addr,expected_halted[s],expected_wait[s],expected_timer,
               pc[s],halted[s],waiting[s],timer[s]);
      if ($isunknown(addr)) begin
        // The row decoder may emit X or zero. No bit may match case(1'b1).
        unknown_checks++;
        for (int a = 0; a < 8; a++)
          if (row[s][a] === 1'b1)
            $fatal(1,"%s %s edge=%0d s=%0d unknown PC %b selected row %b",scenario,side,edges,s,addr,row[s]);
      end else if (row[s] !== row_expected)
        $fatal(1,"%s %s edge=%0d s=%0d PC=%h row exp=%b got=%b",scenario,side,edges,s,addr,row_expected,row[s]);

      fetch_expected = enable && !expected_halted[s] && !expected_wait[s] && expected_timer == 0;
      valid_expected = fetch_expected && word_expected[139:136] != SYNC;
      issue_expected = valid_expected ? word_expected : '0;
      if (oob[s] !== fault || fetched[s] !== word_expected ||
          fetch_en[s] !== fetch_expected || valid[s] !== valid_expected || issued[s] !== issue_expected)
        $fatal(1,"%s %s edge=%0d s=%0d PC=%h OOB/fetch/valid exp=%b%b%b got=%b%b%b IMEM exp=%036h got=%036h issue exp=%036h got=%036h",
               scenario,side,edges,s,addr,fault,fetch_expected,valid_expected,
               oob[s],fetch_en[s],valid[s],word_expected,fetched[s],issue_expected,issued[s]);
      checks++;
    end
  endtask

  // Manual clock. Sample the old instruction before the active edge and
  // settle nonblocking updates before observing the new PC and instruction.
  task automatic step(input pcs_t pc_after, input logic [7:0] halted_after = 0,
                      input logic [15:0] timer_after = 0, input logic [7:0] wait_after = 0,
                      input bit pulse_after = 0);
    check_state("before");
    clk = 1;
    edges++;
    if (rst_n && wr_en) begin
      image[wr_addr][wr_slice] = wr_data;
      writes++;
    end
    if (expected_pulse) expected_releases++;
    expected_pc = pc_after;
    expected_halted = halted_after;
    expected_wait = wait_after;
    expected_timer = timer_after;
    expected_pulse = pulse_after;
    check_state("after");
    clk = 0;
    #1;
  endtask

  task automatic restart(input string name);
    scenario = name;
    enable = 0;
    notify_ext = 0;
    rst_n = 0;
    expected_pc = '0;
    expected_halted = 0;
    expected_wait = 0;
    expected_timer = 0;
    expected_pulse = 0;
    expected_releases = 0;
    for (int a = 0; a < 8; a++)
      for (int s = 0; s < 8; s++) image[a][s] = '0;
    // The asynchronous reset must select row zero before a clock edge.
    wr_en = 1;
    wr_slice = 0;
    wr_addr = 0;
    wr_data = '1;
    step('0);
    wr_en = 0;
    rst_n = 1;
    check_state("reset released");
  endtask

  task automatic load(input int s, input int a, input word_t data);
    wr_en = 1;
    wr_slice = 3'(s);
    wr_addr = 3'(a);
    wr_data = data;
    step('0);
    wr_en = 0;
  endtask

  task automatic load_all(input int a, input logic [3:0] op, input logic [15:0] imm = 0,
                          input logic [15:0] count = 0, input logic [7:0] mask = 0);
    for (int s = 0; s < 8; s++)
      load(s,a,ins(s,a,op,imm,count,mask));
  endtask

  initial begin
    pcs_t targets, b;
    clk = 0;
    rst_n = 1;
    #1;
    if (binary_row !== '0)
      $fatal(1,"Disabled ICU drove a nonzero or unknown row before reset");
    restart("sequential");
    for (int a = 0; a < 8; a++) load_all(a,NOP);
    enable = 1;
    for (int a = 1; a <= 8; a++) begin
      step(lanes(16'(a)));
      if (a == 3) begin
        enable = 0;
        step(lanes(3));
        enable = 1;
      end
    end
    // PC 8 has already issued the synthetic per-slice HALT for one cycle.
    step(lanes(8),8'hff);
    step(lanes(8),8'hff);

    restart("jump and four-state fallback");
    targets = {16'hz002,16'h000z,16'hx002,16'h000x,16'h0007,16'h8000,16'hffff,16'h0008};
    for (int s = 0; s < 8; s++) load(s,0,ins(s,0,JUMP,targets[s]));
    load(3,7,ins(3,7,HALT));
    enable = 1;
    step(targets);
    enable = 0;
    step(targets);
    enable = 1;
    step(targets,8'hff);

    restart("nested saved loops and delays");
    load_all(0,LOOP_SET,0,2,0); // slot 0 starts at the next PC
    load_all(1,LOOP_SET,3,3,1); // slot 1 starts at explicit row 3
    load_all(2,DELAY,0,0);
    load_all(3,DELAY,0,2);
    load_all(4,LOOP_DEC,7,0,3); // use saved PC despite nonzero immediate
    load_all(5,LOOP_DEC,0,0,0);
    load_all(6,LOOP_DEC,2,0,0); // exhausted slot falls through
    load_all(7,HALT);
    enable = 1;
    step(lanes(1));
    for (int outer = 0; outer < 2; outer++) begin
      step(lanes(2));
      step(lanes(3));
      for (int inner = 0; inner < 3; inner++) begin
        step(lanes(3),0,2);
        enable = 0; // timers run to completion even when issue is disabled
        step(lanes(3),0,1);
        step(lanes(4));
        enable = 1;
        step(lanes(inner == 2 ? 5 : 3));
      end
      step(lanes(outer == 0 ? 1 : 6));
    end
    step(lanes(7));
    step(lanes(7),8'hff);

    restart("loop immediate overrides");
    load_all(0,LOOP_SET,7,2,0);
    load_all(1,LOOP_DEC,5,0,0);
    load_all(5,JUMP,1);
    load_all(2,LOOP_SET,2,2,1);
    load_all(3,LOOP_DEC,16'hfffe,0,1);
    enable = 1;
    step(lanes(1));
    step(lanes(5));
    step(lanes(1));
    step(lanes(2));
    step(lanes(3));
    step(lanes(16'hfffe));
    step(lanes(16'hfffe),8'hff);

    restart("saved loop target out of bounds");
    load_all(0,LOOP_SET,8,2,0);
    load_all(1,LOOP_DEC,3,0,2);
    enable = 1;
    step(lanes(1));
    step(lanes(8));
    step(lanes(8),8'hff);

    restart("barrier and notify");
    load(0,0,ins(0,0,SYNC,0,0,8'h07));
    load(0,1,ins(0,1,SYNC,0,0,8'h80));
    load(0,2,ins(0,2,SYNC,0,0,8'h10));
    load(0,3,ins(0,3,HALT));
    load(1,0,ins(1,0,NOTIFY));
    load(1,1,ins(1,1,HALT));
    load(2,0,ins(2,0,NOP));
    load(2,1,ins(2,1,NOP));
    load(2,2,ins(2,2,NOTIFY));
    load(2,3,ins(2,3,HALT));
    for (int s = 3; s < 8; s++) load(s,0,ins(s,0,HALT));
    enable = 1;
    b = '0;
    b[1] = 1;
    b[2] = 1;
    step(b,8'hf8,0,1);
    b[2] = 2;
    step(b,8'hfa,0,1,1); // latched slice 1 and live slice 2
    b[0] = 1;
    b[2] = 3;
    step(b,8'hfa);
    step(b,8'hfe,0,1);
    enable = 0;
    notify_ext = 8'h80;
    expected_pulse = 1;
    b[0] = 2;
    step(b,8'hfe); // a waiting slice can release while disabled
    enable = 1;
    notify_ext = 8'h10;
    expected_pulse = 1;
    b[0] = 3;
    step(b,8'hfe); // immediate release on first SYNC cycle
    notify_ext = 0;
    step(b,8'hff);

    restart("write colliding with fetch");
    load(0,0,ins(0,0,JUMP,0));
    for (int s = 1; s < 8; s++) load(s,0,ins(s,0,HALT));
    enable = 1;
    wr_en = 1;
    wr_slice = 0;
    wr_addr = 0;
    wr_data = ins(0,0,JUMP,7);
    b = '0;
    step(b,8'hfe); // old self-jump wins, new word is visible after the edge
    wr_addr = 7;
    wr_data = ins(0,7,HALT);
    wr_data[1:0] = 2'bxz;
    b[0] = 7;
    step(b,8'hfe); // new PC and just-written data must be visible together
    wr_en = 0;
    step(b,8'hff);

    restart("reset during delay");
    load_all(0,JUMP,5);
    load_all(5,DELAY,0,16'hffff);
    enable = 1;
    step(lanes(5));
    step(lanes(5),0,16'hffff);
    restart("asynchronous restart");
    enable = 1;
    step(lanes(1));
    if (unknown_checks == 0 || fault_checks == 0)
      $fatal(1,"Missing four-state or OOB coverage");
    $display("PC_ROW_PASS edges=%0d checks=%0d writes=%0d oob_checks=%0d unknown_pc_checks=%0d",
             edges,checks,writes,fault_checks,unknown_checks);
    $finish;
  end
endmodule
