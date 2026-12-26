// Independent, port-only status model for the production 16-lane DOT engine.
// Compare output registers even for bubbles. Two arbitrary prior active edges
// are sufficient to overwrite all reference and observed status state.
module dot_status(
    input logic clk, rst_n, valid_i, zero_skip_en_i, accum_en_i, accum_clear_i,
    input logic [2:0] mode_i,
    input logic [7:0] act_scale_e8m0_i, wt_scale_e8m0_i,
    input logic [127:0] act_stream_i, wt_stream_i,
    output logic bad_valid, bad_flags, bad_count, bad_result,
    output logic scaled_nan_to_int, int_to_scaled_nan
);
  logic valid_o, block_zero_skipped_o, nan_inf_flag_o;
  logic [5:0] zero_skip_lanes_o;
  logic signed [31:0] unaccum_dot_o, dot_accum_o;
  logic [31:0] dot_fp32_o;
  groq_mxfp8_nvfp4_dot_engine #(.P_LANES(16)) dut (.*);

  typedef struct packed {
    logic [2:0] mode;
    logic valid, exception, skip;
    logic [5:0] zeros;
  } status_t;
  status_t now, prior, expected;
  logic [31:0] zero_mask;
  always_comb begin
    now = '0;
    now.mode = mode_i;
    now.valid = valid_i;
    now.skip = !act_scale_e8m0_i || !wt_scale_e8m0_i;
    if (mode_i == 5) begin
      now.exception = (&act_scale_e8m0_i[6:0]) || (&wt_scale_e8m0_i[6:0]);
      now.skip = zero_skip_en_i && (!act_scale_e8m0_i[6:0] || !wt_scale_e8m0_i[6:0]);
    end
    zero_mask = '0;
    for (int k = 0; k < 16; ++k) begin
      logic [7:0] a, b;
      a = act_stream_i[k*8 +: 8];
      b = wt_stream_i[k*8 +: 8];
      case (mode_i)
        1: now.exception |= (&a[6:0]) || (&b[6:0]);
        2: now.exception |= (&a[6:2]) || (&b[6:2]);
        4: now.exception |= &a[6:0];
        default: ;
      endcase
      case (mode_i)
        0: zero_mask[k] = !a || !b;
        4: zero_mask[k] = !a[6:0] || !wt_stream_i[k*4 +: 3];
        default: zero_mask[k] = !a[6:0] || !b[6:0];
      endcase
    end
    if (mode_i == 3 || mode_i == 5) begin
      for (int k = 0; k < 32; ++k)
        zero_mask[k] = !act_stream_i[k*4 +: 3] || !wt_stream_i[k*4 +: 3];
    end
    for (int k = 0; k < 32; ++k) now.zeros += {5'b0, zero_mask[k]};
    if (now.skip) now.zeros = (mode_i == 3 || mode_i == 5) ? 6'd32 : 6'd16;
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      prior <= '0;
      expected <= '0;
    end else begin
      prior <= now;
      expected <= prior;
    end
  end

  assign bad_valid = valid_o != expected.valid;
  assign bad_flags = {block_zero_skipped_o, nan_inf_flag_o} != {expected.skip, expected.exception};
  assign bad_count = zero_skip_lanes_o != expected.zeros;
  assign bad_result = (expected.exception && dot_fp32_o != 32'h7fc00000) ||
                      (expected.skip && !expected.exception && dot_fp32_o != 0) ||
                      (expected.skip && unaccum_dot_o != 0);
  assign scaled_nan_to_int = expected.mode == 5 && expected.valid && expected.exception &&
                             expected.skip && prior.mode == 0 && !prior.valid &&
                             nan_inf_flag_o && dot_fp32_o == 32'h7fc00000 && valid_o;
  assign int_to_scaled_nan = expected.mode == 0 && !expected.valid && prior.mode == 5 &&
                             prior.exception && prior.valid && !nan_inf_flag_o && !valid_o;
endmodule
