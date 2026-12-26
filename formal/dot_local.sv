module dot_local(
  input logic [2:0] mode,
  input logic skip,
  input logic clk, rst_n, valid, accum_en, accum_clear,
  input logic [7:0] ascale, wscale,
  input logic [127:0] a, w,
  output wire flags_bad,
  output wire scale_bad,
  output wire [15:0] lane_bad
);
  wire [511:0] l0, l1;
  wire [15:0] z0, z1, n0, n1;
  wire [31:0] s0, s1;
  dot_ref #(.P_LANES(16)) u0 (
    .clk(clk), .rst_n(rst_n), .valid_i(valid), .mode_i(mode),
    .zero_skip_en_i(skip), .accum_en_i(accum_en), .accum_clear_i(accum_clear),
    .act_scale_e8m0_i(ascale), .wt_scale_e8m0_i(wscale),
    .act_stream_i(a), .wt_stream_i(w), .probe_lanes(l0), .probe_zero(z0),
    .probe_nan(n0), .probe_scaled(s0)
  );
  dot_impl #(.P_LANES(16)) u1 (
    .clk(clk), .rst_n(rst_n), .valid_i(valid), .mode_i(mode),
    .zero_skip_en_i(skip), .accum_en_i(accum_en), .accum_clear_i(accum_clear),
    .act_scale_e8m0_i(ascale), .wt_scale_e8m0_i(wscale),
    .act_stream_i(a), .wt_stream_i(w), .probe_lanes(l1), .probe_zero(z1),
    .probe_nan(n1), .probe_scaled(s1)
  );
  assign flags_bad = {z0,n0} != {z1,n1};
  assign scale_bad = s0 != s1;
  for (genvar i = 0; i < 16; i++) begin : gen_lane
    wire signed [31:0] lhs = l0[32*i +: 32];
    wire signed [31:0] rhs = l1[32*i +: 32];
    assign lane_bad[i] = (lhs != rhs) || (rhs[31:25] != {7{rhs[24]}});
  end
endmodule
