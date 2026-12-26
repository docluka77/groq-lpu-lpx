// Both instances contain the actual loop of the corresponding frozen RTL.
// A free signed term over-approximates each result proven by dot_local.
module dot_loop_step(
  input  wire [3:0] k,
  input  wire signed [31:0] prefix,
  input  wire signed [24:0] term,
  output wire bad
);
  wire signed [31:0] ref_next, impl_next;
  dot_step_ref #(.P_LANES(16)) u_ref (
    .lemma_k(k), .lemma_prefix(prefix), .lemma_term(term), .lemma_next(ref_next),
    .clk(1'b0), .rst_n(1'b1), .valid_i(1'b1), .mode_i('0),
    .zero_skip_en_i(1'b0), .accum_en_i(1'b0), .accum_clear_i(1'b0),
    .act_scale_e8m0_i('0), .wt_scale_e8m0_i('0),
    .act_stream_i('0), .wt_stream_i('0)
  );
  dot_step_impl #(.P_LANES(16)) u_impl (
    .lemma_k(k), .lemma_prefix(prefix), .lemma_term(term), .lemma_next(impl_next),
    .clk(1'b0), .rst_n(1'b1), .valid_i(1'b1), .mode_i('0),
    .zero_skip_en_i(1'b0), .accum_en_i(1'b0), .accum_clear_i(1'b0),
    .act_scale_e8m0_i('0), .wt_scale_e8m0_i('0),
    .act_stream_i('0), .wt_stream_i('0)
  );

  wire signed [31:0] count = {28'd0, k};
  wire signed [31:0] low = -(count <<< 24);
  wire signed [31:0] high = (count <<< 24) - count;
  wire signed [31:0] expected = prefix + 32'(term);
  assign bad = (prefix >= low && prefix <= high) &&
               ((ref_next != expected) || (impl_next != expected) ||
                (expected < low - 32'sd16777216) || (expected > high + 32'sd16777215));
endmodule
