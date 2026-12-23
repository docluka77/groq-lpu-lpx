// Compare all visible outputs to both the historical RTL and a scalar model.
// Inputs change on falling edges. Check after NBA on every rising edge.
`timescale 1ns/1ps
module tb_mxm_retime;
  bit clk;
  always #5 clk = !clk;
  logic rst_n, act_zero_gate_en_i, accum_clear_i, accum_preload_en_i;
  logic stream_act_valid_i, stream_wt_valid_i, bg_wt_load_en_i;
  logic [3:0] mxm_op_i, prec_mode_i, weight_row_idx_i, bg_wt_row_idx_i;
  logic [127:0] stream_act_data_i, stream_wt_data_i, bg_wt_data_i;
  logic [511:0] accum_preload_data_i;
  typedef struct packed {
    logic bank;
    logic [15:0] mask;
    logic [4:0] count;
    logic valid;
    logic [127:0] data;
    logic [511:0] accum;
  } result_t;
  result_t actual, original, model;
  groq_mxm_slice #(.P_ENABLE_FP8(0), .P_ENABLE_FP16(0)) dut (
    .active_bank_o(actual.bank), .zero_skip_gate_mask_o(actual.mask),
    .zero_skip_count_o(actual.count), .out_valid_o(actual.valid),
    .stream_out_data_o(actual.data), .accum_vec_o(actual.accum), .*);
  base_mxm_slice #(.P_ENABLE_FP8(0), .P_ENABLE_FP16(0)) old_rtl (
    .active_bank_o(original.bank), .zero_skip_gate_mask_o(original.mask),
    .zero_skip_count_o(original.count), .out_valid_o(original.valid),
    .stream_out_data_o(original.data), .accum_vec_o(original.accum), .*);

  byte signed weights[2][16][16];
  int signed pending[16];
  bit pending_valid;
  int issued, consecutive, collisions, resets;
  task automatic tick_model;
    int signed sum, a, w;
    int bank;
    if (!rst_n) begin
      model = '0;
      pending_valid = 0;
      foreach (weights[b,r,c]) weights[b][r][c] = 0;
      foreach (pending[c]) pending[c] = 0;
      resets++;
    end else begin
      model.valid = pending_valid;
      pending_valid = mxm_op_i == 4 && stream_act_valid_i;
      if (pending_valid) issued++;
      if (pending_valid && model.valid) consecutive++;
      bank = model.bank;
      for (int c=0; c<16; c++) begin
        model.accum[32*c+:32] = pending[c];
        model.data[8*c+:8] = pending[c][7:0];
        if (accum_clear_i || mxm_op_i == 6) pending[c] = 0;
        else if (accum_preload_en_i || mxm_op_i == 7)
          pending[c] = accum_preload_data_i[32*c+:32];
        else if (pending_valid) begin
          sum = 0;
          for (int r=0; r<16; r++) begin
            a = $signed(stream_act_data_i[8*r+:8]);
            w = weights[bank][r][c];
            sum += a*w;
          end
          pending[c] += sum;
        end
      end
      // The background port wins the entire inactive-bank write port.
      for (int b=0; b<2; b++) begin
        if (bg_wt_load_en_i && b!=bank) begin
          if (mxm_op_i == b+1) collisions++;
          for (int c=0; c<16; c++)
            weights[b][bg_wt_row_idx_i][c] = bg_wt_data_i[8*c+:8];
        end else if (mxm_op_i == b+1) begin
          for (int c=0; c<16; c++)
            weights[b][weight_row_idx_i][c] = stream_wt_valid_i ?
              stream_wt_data_i[8*c+:8] : stream_act_data_i[8*c+:8];
        end
      end
      if (mxm_op_i == 3) model.bank = !model.bank;
    end
    for (int r=0; r<16; r++)
      model.mask[r] = act_zero_gate_en_i && stream_act_data_i[8*r+:8] == 0;
    model.count = $countones(model.mask);
  endtask

  initial begin
    rst_n = 0;
    for (int n=0; n<4096; n++) begin
      @(negedge clk);
      rst_n = n != 0 && n != 39 && n%997 != 0;
      mxm_op_i = $urandom_range(2) == 0 ? 4 : $urandom_range(7);
      prec_mode_i = $urandom;
      stream_act_valid_i = $urandom_range(4) != 0;
      stream_wt_valid_i = $urandom;
      weight_row_idx_i = $urandom;
      bg_wt_row_idx_i = $urandom;
      bg_wt_load_en_i = $urandom;
      act_zero_gate_en_i = $urandom;
      accum_clear_i = $urandom_range(31)==0;
      accum_preload_en_i = $urandom_range(15)==0;
      for (int i=0; i<16; i++) begin
        stream_act_data_i[i*8+:8] = $urandom_range(4)==0 ? 0 : $urandom;
        stream_wt_data_i[i*8+:8] = $urandom;
        bg_wt_data_i[i*8+:8] = $urandom;
        accum_preload_data_i[i*32+:32] = $urandom;
      end
      if (n<40) begin
        act_zero_gate_en_i = 1;
        stream_act_valid_i = 1;
        stream_wt_valid_i = 1;
        bg_wt_load_en_i = n<=16;
        weight_row_idx_i = n-1;
        bg_wt_row_idx_i = n-1;
        accum_clear_i = n==29;
        accum_preload_en_i = n==29;
        stream_wt_data_i = {16{8'h80}};
        bg_wt_data_i = {16{8'h7f}};
        stream_act_data_i = n==19 ? '0 : n==23 ? {16{8'h81}} : {16{8'h80}};
        accum_preload_data_i = n==17 ? {16{32'h7fffffff}} : {16{32'h80000000}};
        mxm_op_i = n<=16 ? 1 : (n==17 || n==25) ? 7 : n==24 ? 3 : 4;
      end
      if (n>=4094) begin
        mxm_op_i = 0;
        accum_clear_i = 0;
        accum_preload_en_i = 0;
      end
      @(posedge clk);
      tick_model();
      #1;
      if (actual !== model || original !== model || $isunknown(actual))
        $fatal(1, "edge=%0d op=%0d new=%h old=%h model=%h", n, mxm_op_i, actual, original, model);
    end
    if (!issued || !consecutive || !collisions || resets<2) $fatal(1, "missing coverage");
    $display("MXM_RETIME_PASS edges=4096 issued=%0d consecutive=%0d collisions=%0d resets=%0d",
             issued, consecutive, collisions, resets);
    $finish;
  end
endmodule
