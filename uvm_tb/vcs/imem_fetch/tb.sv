`timescale 1ns/1ps
// Standalone VCS test. Compile rtl/groq_lpu_imem.sv and this file with
// +incdir+rtl -top imem_fetch_tb. No UVM or implementation hierarchy needed.
module imem_fetch_case #(parameter int DEPTH = 8) (output bit done);
  localparam int AW = (DEPTH > 1) ? $clog2(DEPTH) : 1;
  logic clk, rst_n, wr_en;
  logic [2:0] wr_slice;
  logic [AW-1:0] wr_addr;
  logic [143:0] wr_data;
  logic [7:0][15:0] pc;
  wire [7:0][143:0] bundle;
  wire [7:0] oob;

  groq_lpu_imem #(.P_NUM_SLICES(8), .P_DEPTH(DEPTH)) dut (
    .clk(clk), .rst_n(rst_n), .wr_en_i(wr_en), .wr_slice_i(wr_slice),
    .wr_addr_i(wr_addr), .wr_data_i(wr_data), .pc_slice_i(pc),
`ifndef GROQ_LEGACY_IMEM_PORTS
    .pc_row_i('0),
`endif
    .bundle_o(bundle), .pc_oob_o(oob)
  );

  // Address-major scalar model. Use the ISA bit layout directly for HALT
  // (target [143:140], ICU opcode 6 [139:136], other fields all zero).
  logic [143:0] image [0:DEPTH-1][0:7];
  int unsigned checks, writes;
  bit [31:0] state;

  task automatic check_fetch();
    logic [143:0] expected;
    bit fault;
    #1;
    for (int s = 0; s < 8; s++) begin
      fault = $isunknown(pc[s]) || (int'(pc[s]) >= DEPTH);
      if (fault) expected = {4'(s), 4'd6, 136'd0};
      else       expected = image[pc[s]][s];
      if (oob[s] !== fault || bundle[s] !== expected)
        $fatal(1, "%m t=%0t depth=%0d slice=%0d pc=%b write=%b:%0d/%0d expected=%b:%036h got=%b:%036h",
               $time, DEPTH, s, pc[s], wr_en, wr_slice, wr_addr,
               fault, expected, oob[s], bundle[s]);
      checks++;
    end
  endtask

  // No automatic clock. PC changes between calls must be visible without
  // an edge. With PC held at the write address observe old, then new data.
  task automatic tick();
    check_fetch();
    clk = 1;
    if (rst_n && wr_en) begin
      image[wr_addr][wr_slice] = wr_data;
      writes++;
    end
    check_fetch();
    clk = 0;
    #1;
  endtask

  task automatic reset_and_check();
    rst_n = 0;
    wr_en = 1;
    wr_slice = 3;
    wr_addr = AW'(DEPTH-1);
    wr_data = '1;
    for (int a = 0; a < DEPTH; a++)
      for (int s = 0; s < 8; s++) image[a][s] = '0;
    // Check every row before any edge and then a write suppressed by reset.
    for (int a = 0; a < DEPTH; a++) begin
      pc = {8{16'(a)}};
      check_fetch();
    end
    tick();
    wr_en = 0;
    rst_n = 1;
    check_fetch();
  endtask

  initial begin
    clk = 0;
    rst_n = 1;
    wr_en = 0;
    wr_slice = '0;
    wr_addr = '0;
    wr_data = '0;
    pc = '0;
    state = 32'h7359_a128 ^ DEPTH;
    #1;
    reset_and_check();

    // Seed every bit of every row, with eight independently addressed reads.
    for (int a = 0; a < DEPTH; a++) begin
      for (int s = 0; s < 8; s++) begin
        wr_slice = 3'(s);
        wr_addr = AW'(a);
        for (int k = 0; k < 8; k++) pc[k] = 16'((a+k) % DEPTH);
        pc[s] = 16'(a);
        for (int i = 0; i < 9; i++) begin
          state = state * 32'd1664525 + 32'd1013904223;
          wr_data[16*i +: 16] = state[31:16];
        end
        wr_en = 1;
        tick();
        wr_en = 0;
        wr_data = ~wr_data;
        tick(); // Disabled write, all eight PCs held.
      end
    end

    // A four-state simulation must also preserve a selected X/Z bit.
    wr_en = 1;
    wr_slice = 6;
    wr_addr = 0;
    pc = '0;
    wr_data = {72{2'bxz}};
    tick();
    wr_en = 0;

    // Each affine offset permutes all 65,536 addresses for its slice.
    // This includes every high-bit alias of every physical row.
    for (int p = 0; p < 65536; p++) begin
      for (int s = 0; s < 8; s++) pc[s] = 16'(p + s*8191);
      check_fetch();
    end
    // X/Z in any bit of an otherwise valid PC must clamp to slice HALT.
    for (int b = 0; b < 16; b++) begin
      pc = '0;
      for (int s = 0; s < 8; s++) pc[s][b] = 1'bx;
      check_fetch();
      for (int s = 0; s < 8; s++) pc[s][b] = 1'bz;
      check_fetch();
    end

    // Back-to-back overwrites while other slices independently cross OOB.
    wr_en = 1;
    for (int n = 0; n < 144; n++) begin
      wr_slice = 3'(n);
      wr_addr = AW'((n/8) % DEPTH);
      wr_data = 144'd1 << n;
      for (int s = 0; s < 8; s++) pc[s] = 16'((n+s) % (DEPTH+1));
      pc[wr_slice] = 16'(wr_addr);
      tick();
    end
    reset_and_check();
    $display("IMEM_CASE_PASS depth=%0d slices=8 checked_fetches=%0d writes=%0d", DEPTH, checks, writes);
    done = 1;
  end
endmodule

module imem_fetch_tb;
  wire [3:0] done;
  imem_fetch_case #(.DEPTH(1))   one   (done[0]);
  imem_fetch_case #(.DEPTH(7))   odd   (done[1]);
  imem_fetch_case #(.DEPTH(8))   chip  (done[2]);
  imem_fetch_case #(.DEPTH(256)) large_case (done[3]);
  initial begin
    wait (&done);
    $display("IMEM_FETCH_PASS depths=1,7,8,256");
    $finish;
  end
  initial #200000 $fatal(1, "IMEM fetch timeout, done=%b", done);
endmodule
