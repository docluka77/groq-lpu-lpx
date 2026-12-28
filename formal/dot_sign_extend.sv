// No constraints on mode, operand, scale, prior state, enable or reset.
// The mapped design keeps bits 0..27 and 31 of this 32-bit stage.
module dot_sign_extend (
    input logic clk, rst_n, valid_i, zero_skip_en_i, accum_en_i, accum_clear_i,
    input logic [2:0] mode_i,
    input logic [7:0] act_scale_e8m0_i, wt_scale_e8m0_i,
    input logic [127:0] act_stream_i, wt_stream_i,
    output logic bad_d, bad_q, negative, positive
);
    wire valid_o, block_zero_skipped_o, nan_inf_flag_o;
    wire signed [31:0] unaccum_dot_o, dot_accum_o;
    wire [31:0] dot_fp32_o;
    wire [5:0] zero_skip_lanes_o;
    groq_mxfp8_nvfp4_dot_engine #(.P_LANES(16)) dut (.*);
    wire [31:0] d = dut.tree_sum_comb;
    wire [31:0] q = dut.s1_tree_sum_q;
    assign bad_d = d[30:28] != {3{d[31]}};
    assign bad_q = q[30:28] != {3{q[31]}};
    assign negative = q[31];
    assign positive = !q[31] && |q;
endmodule
