// Compare every sampled bit, including bubbles and the accumulator after reset.
// Inputs settle a full time unit before the rising edge. No SDF is loaded.
module tb_dot_mapped;
  logic clk = 0, rst_n = 1, valid_i, zero_skip_en_i, accum_en_i, accum_clear_i;
  logic [2:0] mode_i;
  logic [7:0] act_scale_e8m0_i, wt_scale_e8m0_i;
  logic [127:0] act_stream_i, wt_stream_i;
  wire [104:0] ref_y, gate_y;
  groq_mxfp8_nvfp4_dot_engine #(.P_LANES(16)) gold (
    .valid_o(ref_y[104]), .unaccum_dot_o(ref_y[103:72]), .dot_accum_o(ref_y[71:40]),
    .dot_fp32_o(ref_y[39:8]), .zero_skip_lanes_o(ref_y[7:2]),
    .block_zero_skipped_o(ref_y[1]), .nan_inf_flag_o(ref_y[0]), .*);
  dot_asap7_mapped impl (
    .valid_o(gate_y[104]), .unaccum_dot_o(gate_y[103:72]), .dot_accum_o(gate_y[71:40]),
    .dot_fp32_o(gate_y[39:8]), .zero_skip_lanes_o(gate_y[7:2]),
    .block_zero_skipped_o(gate_y[1]), .nan_inf_flag_o(gate_y[0]), .*);

  int unsigned state = 'h53e2a1f9;
  int samples, returns, nonzero, resets;
  bit [7:0] modes;
  bit pending;
  bit [2:0] prev_mode;
  function automatic int unsigned word32();
    state ^= state << 13;
    state ^= state >> 17;
    state ^= state << 5;
    return state;
  endfunction

  task automatic compare_outputs;
    if ($isunknown(ref_y) || $isunknown(gate_y) || ref_y !== gate_y)
      $fatal(1, "GATE_MISMATCH sample=%0d gold=%h gate=%h", samples, ref_y, gate_y);
  endtask
  initial begin
    for (int i=0; i<8192; i++) begin
      for (int j=0; j<4; j++) begin
        act_stream_i[j*32+:32] = word32();
        wt_stream_i[j*32+:32] = word32();
      end
      {act_scale_e8m0_i, wt_scale_e8m0_i, valid_i, accum_en_i, accum_clear_i,
       zero_skip_en_i, mode_i} = 23'(word32());
      if (i%4 == 0) valid_i = 1;
      if (i%7 == 0) act_scale_e8m0_i = 0;
      if (i%9 == 0) wt_stream_i = 0;
      if (i%11 == 0) {act_scale_e8m0_i,wt_scale_e8m0_i} = 16'h7f7f;
      if (i%13 == 0) begin
        {mode_i,valid_i,accum_en_i,accum_clear_i} = {3'd5,3'b110};
        {act_scale_e8m0_i,wt_scale_e8m0_i} = 16'h0138;
        act_stream_i = {32{4'h7}};
        wt_stream_i = act_stream_i;
      end
      if (i == 1 || i == 2) begin
        // Two consecutive 32 x (12 * 12) sums in quarter-unit encoding.
        {mode_i,valid_i,accum_en_i,accum_clear_i} = {3'd3,2'b11,(i == 1)};
        {act_scale_e8m0_i,wt_scale_e8m0_i} = 16'h7f7f;
        act_stream_i = {32{4'h7}};
        wt_stream_i = act_stream_i;
      end
      #1; rst_n = (i%503 != 0);
      #1;
      if (!rst_n) begin
        compare_outputs();
        if (gate_y !== '0) $fatal(1, "asynchronous reset");
        resets++;
      end
      clk = 1; #1;
      if (i == 3 && $test$plusargs("BREAK_ACCUM"))
        force impl.dot_accum_o[0] = 1'b1;
      compare_outputs();
      if (i == 2 || i == 3) begin
        if (gate_y[103:72] != 4608 || gate_y[71:40] != (i == 2 ? 4608 : 9216))
          $fatal(1, "consecutive result check");
      end
      if (gate_y[104] !== (pending && rst_n)) $fatal(1, "valid phase");
      if (gate_y[104]) begin
        returns++;
        modes[prev_mode] = 1;
        if (gate_y[103:72] != 0) nonzero++;
      end
      samples++;
      pending = rst_n && valid_i;
      prev_mode = mode_i;
      clk = 0;
    end
    if (modes != '1 || nonzero < 100 || returns < 4000 || resets != 17)
      $fatal(1, "insufficient output coverage");
    $display("DOT_GATE_COMPARE samples=%0d returns=%0d nonzero=%0d modes=%h resets=%0d",
             samples,returns,nonzero,modes,resets);
    $finish;
  end
endmodule
