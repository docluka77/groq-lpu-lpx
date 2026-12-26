// Compare the issued operand tree and all visible results, including bubbles.
`timescale 1ns/1ps
module tb_dot_preselect;
  bit clk, rst_n;
  logic valid_i, zero_skip_en_i, accum_en_i, accum_clear_i;
  logic [2:0] mode_i;
  logic [7:0] act_scale_e8m0_i, wt_scale_e8m0_i;
  logic [127:0] act_stream_i, wt_stream_i;
  typedef struct packed {
    logic valid;
    logic signed [31:0] raw, acc;
    logic [31:0] fp;
    logic [5:0] zeros;
    logic block_skip, nan_inf;
  } result_t;
  wire result_t ref_out, got;
`define DOT_PORTS(R) \
    .valid_o(R.valid), .unaccum_dot_o(R.raw), .dot_accum_o(R.acc), \
    .dot_fp32_o(R.fp), .zero_skip_lanes_o(R.zeros), \
    .block_zero_skipped_o(R.block_skip), .nan_inf_flag_o(R.nan_inf), .*
  groq_mxfp8_nvfp4_dot_engine_ref #(.P_LANES(16)) gold (`DOT_PORTS(ref_out));
  groq_mxfp8_nvfp4_dot_engine     #(.P_LANES(16)) dut  (`DOT_PORTS(got));
`undef DOT_PORTS

  logic prev_valid, prev_acc, prev_clear;
  bit prev_known;
  int last_sum, cycles, resets, byte_modes, nibbles, mixed, xz, invalid_acc, saturated;
  int directed, exact_min;
  bit [7:0] modes;
  bit [65535:0] seen;
  logic [278:0] packet;
  string phase;

  task automatic tick(input bit known = 1, input bit check_tree = 0, input int tree = 0);
    longint signed total;
    int expected;
    #3 clk = 1;
    #1 cycles++;
    if (got !== ref_out || dut.s1_tree_sum_q !== gold.s1_tree_sum_q)
      $fatal(1,"cycle=%0d phase=%s mode=%b scales=%h,%h a=%h w=%h tree=%h/%h outputs=%b/%b",
             cycles,phase,mode_i,act_scale_e8m0_i,wt_scale_e8m0_i,act_stream_i,wt_stream_i,
             dut.s1_tree_sum_q,gold.s1_tree_sum_q,got,ref_out);
    if (got.valid !== (rst_n ? prev_valid : 1'b0) ||
        dut.s1_valid_q !== (rst_n ? valid_i : 1'b0))
      $fatal(1,"cycle=%0d incorrect two-stage valid",cycles);
    if (!rst_n) begin
      if ({got,dut.s1_tree_sum_q} !== '0) $fatal(1,"reset mismatch");
      resets++;
    end else begin
      if (known && $isunknown(dut.s1_tree_sum_q)) $fatal(1,"unknown tree at %0d",cycles);
      if (check_tree) begin
        if (dut.s1_tree_sum_q !== tree)
          $fatal(1,"cycle=%0d mode=%d tree=%0d expected=%0d",cycles,mode_i,dut.s1_tree_sum_q,tree);
        directed++;
      end
      if (prev_known) begin
        if ($isunknown(got)) $fatal(1,"unknown result at %0d",cycles);
        // The existing accumulator also updates on invalid inputs.
        total = prev_clear ? 0 : last_sum;
        total = total + $signed(got.raw);
        if (!prev_acc) expected = prev_clear ? 0 : $signed(got.raw);
        else if (total > 2147483647) expected = 2147483647;
        else if (total < -64'sd2147483648) expected = -2147483647;
        else expected = total[31:0];
        if (got.acc !== expected)
          $fatal(1,"cycle=%0d sum=%0d expected=%0d",cycles,$signed(got.acc),expected);
        if (!prev_valid && prev_acc && !prev_clear && got.raw != 0) invalid_acc++;
        if (got.acc == 32'h8000_0000) exact_min++;
        if (got.raw == 32'h7fff_ffff || got.raw == 32'h8000_0001) saturated++;
      end
    end
    last_sum = $signed(got.acc);
    prev_valid = rst_n ? valid_i : 0;
    prev_known = known || !rst_n;
    prev_acc = rst_n && accum_en_i;
    prev_clear = !rst_n || accum_clear_i;
    #1 clk = 0;
    #1;
  endtask

  task automatic vector(input int m, input logic [127:0] a,w,
                        input logic [7:0] sa,sw, input int tree);
    mode_i = m[2:0];
    act_stream_i = a;
    wt_stream_i = w;
    act_scale_e8m0_i = sa;
    wt_scale_e8m0_i = sw;
    tick(1,1,tree);
  endtask

  initial begin
    logic [15:0] p;
    logic u;
    phase = "reset";
    valid_i = 1;
    accum_en_i = 1;
    accum_clear_i = 0;
    zero_skip_en_i = 1;
    mode_i = 0;
    act_stream_i = '1;
    wt_stream_i = '1;
    act_scale_e8m0_i = 127;
    wt_scale_e8m0_i = 127;
    repeat (2) tick();
    rst_n = 1;
    phase = "bounds";
    vector(0,{16{8'h80}},{16{8'h80}},127,127,262144);
    valid_i = 0;
    vector(0,{16{8'h80}},{16{8'h7f}},127,127,-260096);
    valid_i = 1;
    vector(1,{16{8'h38}},{16{8'h38}},127,127,16384);
    vector(2,{16{8'h3c}},{16{8'h3c}},127,127,16384);
    vector(1,{16{8'h7f}},{16{8'h7f}},255,255,235929600);
    repeat (2) vector(1,{16{8'h7e}},{16{8'h7e}},140,140,205520896);
    repeat (3) vector(2,{16{8'hfb}},{16{8'h7b}},140,140,-205520896);
    // -INT_MAX followed by -1 is exactly representable, not overflow.
    vector(0,128'hff,128'h01,127,127,-1);
    vector(3,{32{4'hf}},{32{4'h7}},127,127,-4608);
    vector(4,{16{8'h38}},{32{4'h2}},127,127,32768);
    vector(5,'1,'1,8'h7f,8'h7f,16200);
    vector(5,128'h9,128'h1,8'h39,8'h3a,-2);
    vector(5,'1,'1,8'h80,8'h38,0);
    vector(1,'1,'1,0,255,0);
    // Reset while valid data and a nonzero accumulation are in flight.
    vector(0,128'h5,128'h3,127,127,15);
    rst_n = 0;
    #1;
    if ({got,ref_out,dut.s1_tree_sum_q,gold.s1_tree_sum_q} !== '0)
      $fatal(1,"asynchronous reset failed");
    tick();
    rst_n = 1;

    // A permutation of all 16-bit pairs, distributed over the 16 lanes.
    // Count issued input pairs, not individually observed lane outputs.
    phase = "byte pairs";
    for (int m = 0; m < 8; m++) begin
      mode_i = m[2:0];
      seen = '0;
      act_scale_e8m0_i = m == 5 ? 8'h38 : 8'd127;
      wt_scale_e8m0_i = act_scale_e8m0_i;
      for (int g = 0; g < 4096; g++) begin
        valid_i = 1;
        zero_skip_en_i = g[0];
        accum_en_i = (g % 7 != 0);
        accum_clear_i = (g % 31 == 0);
        for (int j = 0; j < 16; j++) begin
          p = 16'((16*g+j)*16'h9e37 + 16'h4291);
          p = p ^ (p >> 5);
          act_stream_i[j*8+:8] = p[15:8];
          wt_stream_i[j*8+:8] = p[7:0];
          seen[p] = 1;
        end
        tick();
      end
      if (!(&seen)) $fatal(1,"incomplete byte pairs mode=%0d",m);
      modes[m] = 1;
      byte_modes++;
    end

    phase = "packed pairs";
    valid_i = 1;
    accum_en_i = 1;
    accum_clear_i = 0;
    for (int m = 3; m <= 5; m++) begin
      mode_i = m[2:0];
      for (int g = 0; g < (m == 4 ? 256 : 8); g++) begin
        act_stream_i = '0;
        wt_stream_i = '0;
        act_scale_e8m0_i = m == 5 ? 8'h3d : 127;
        wt_scale_e8m0_i = m == 5 ? 8'h3b : 127;
        if (m == 4) begin
          for (int j = 0; j < 16; j++) begin
            act_stream_i[8*j+:8] = 8'(g + 29*j);
            wt_stream_i[4*j+:4] = j[3:0];
            mixed++;
          end
        end else begin
          for (int j = 0; j < 32; j++) begin
            p = 8'((32*g+j)*173+23);
            p = p ^ (p >> 3);
            act_stream_i[4*j+:4] = p[7:4];
            wt_stream_i[4*j+:4] = p[3:0];
            nibbles++;
          end
        end
        tick();
      end
    end
    // Every scale byte in both positions, including signed zero and NaN.
    phase = "scales";
    for (int m = 0; m < 8; m++) begin
      mode_i = m[2:0];
      act_stream_i = {8{16'hfe73}};
      wt_stream_i = {8{16'h7b42}};
      for (int g = 0; g < 256; g++) begin
        valid_i = (g % 19 != 18);
        zero_skip_en_i = g[0];
        act_scale_e8m0_i = g[7:0];
        wt_scale_e8m0_i = 8'(g*73+45);
        tick();
      end
    end
    phase = "four-state";
    for (int z = 0; z < 2; z++) begin
      u = z ? 1'bz : 1'bx;
      if (!$isunknown(u)) $fatal(1,"requires four-state simulation");
      for (int m = 0; m < 8; m++) begin
        for (int k = 0; k < 279; k++) begin
          packet = {1'b1,m[2:0],1'b1,1'b0,1'b0,
                    (k >= 264 ? 8'h80 : 8'h3b),(k >= 256 && k < 264 ? 8'h00 : 8'h3f),
                    {4{32'h0080_ff39}},{4{32'h807b_017f}}};
          packet[k] = u;
          {valid_i,mode_i,zero_skip_en_i,accum_en_i,accum_clear_i,
           act_scale_e8m0_i,wt_scale_e8m0_i,act_stream_i,wt_stream_i} = packet;
          tick(0);
          xz++;
        end
      end
    end
    phase = "drain";
    valid_i = 0;
    accum_en_i = 0;
    accum_clear_i = 1;
    zero_skip_en_i = 1;
    repeat (2) vector(0,0,0,127,127,0);
    if (modes != '1 || byte_modes != 8 || nibbles != 512 || mixed != 4096 ||
        xz != 4464 || resets != 3 || directed != 20 || exact_min == 0 || invalid_acc == 0 ||
        saturated < 6 || got !== ref_out || got.valid !== 0)
      $fatal(1,"coverage cycles=%0d directed=%0d xz=%0d invalid_acc=%0d sat=%0d",
             cycles,directed,xz,invalid_acc,saturated);
    $display("DOT_PRESELECT_PASS cycles=%0d modes=%0d byte_pairs_per_mode=65536 packed_pairs=%0d mixed_pairs=%0d directed=%0d xz=%0d resets=%0d invalid_acc=%0d saturated=%0d exact_min=%0d",
             cycles,byte_modes,nibbles,mixed,directed,xz,resets,invalid_acc,saturated,exact_min);
    $finish;
  end
endmodule
