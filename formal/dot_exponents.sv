// Compare both physical S1 scale registers to an independent effective-exponent
// calculation. All input fields are unconstrained, including valid and reset.
module dot_exponents(
    input logic clk, rst_n, valid_i, zero_skip_en_i, accum_en_i, accum_clear_i,
    input logic [2:0] mode_i,
    input logic [7:0] act_scale_e8m0_i, wt_scale_e8m0_i,
    input logic [127:0] act_stream_i, wt_stream_i,
    output logic bad_exponents
);
  logic valid_o, block_zero_skipped_o, nan_inf_flag_o;
  logic [5:0] zero_skip_lanes_o;
  logic signed [31:0] unaccum_dot_o, dot_accum_o;
  logic [31:0] dot_fp32_o;
  groq_mxfp8_nvfp4_dot_engine #(.P_LANES(16)) dut (.*);
  logic [7:0] act_exp, wt_exp;

  function automatic logic [7:0] effective(input logic [7:0] x, input logic [2:0] m);
    // Offset from the smallest normal. Codes 0 and 1 have the same exponent.
    if (m != 5) return x;
    if (x[6:3] < 2) return 8'd121;
    return 8'd121 + ({4'd0, x[6:3]} - 8'd1);
  endfunction

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      act_exp <= '0;
      wt_exp <= '0;
    end else begin
      act_exp <= effective(act_scale_e8m0_i, mode_i);
      wt_exp <= effective(wt_scale_e8m0_i, mode_i);
    end
  end
  assign bad_exponents = {dut.s1_act_scale_q, dut.s1_wt_scale_q} != {act_exp, wt_exp};
endmodule
