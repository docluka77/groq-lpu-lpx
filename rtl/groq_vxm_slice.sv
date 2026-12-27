// =============================================================================
// File: rtl/groq_vxm_slice.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Vector Execution Module (VXM) Spatial Functional Slice (Hop 3)
//              - 16-Lane Point-wise SIMD Arithmetic (ADD, SUB, MUL, FMA, MAX, MIN)
//              - Nonlinear Activation LUT + Linear Interpolation Engine
//                (ReLU, SiLU, SwiGLU, GELU, Softmax EXP_LUT, RMSNorm RSQRT_LUT)
//              - 4-Level Balanced Spatial 16-Lane Reduction Trees
//                (VXM_REDUCE_SUM exact 16-lane adder tree, VXM_REDUCE_MAX comparator tree)
//              - Dynamic Quantizer / Scaler (VXM_QUANT_SCALE to INT8 / FP8 E4M3)
//              - Operand Isolation Power Gating for Multiplier & LUT Datapaths
// =============================================================================
`ifndef GROQ_VXM_SLICE_SV
`define GROQ_VXM_SLICE_SV

`include "groq_pkg.sv"

/* verilator lint_off DECLFILENAME */
module groq_vxm_lane (
  input  logic               op_valid_i,
  input  logic               is_mul_op_i,
  input  logic               is_lut_op_i,
  input  logic [3:0]         vxm_op_i,
  input  logic [3:0]         prec_mode_i,
  input  logic [2:0]         quant_shift_i,
  input  logic               use_accum_32b_i,
  input  logic signed [7:0]  in_a_i,
  input  logic signed [7:0]  in_b_i,
  input  logic signed [7:0]  in_c_i,
  input  logic signed [31:0] in_acc32_i,
  input  logic signed [15:0] tree_sum_scalar_i,
  input  logic signed [7:0]  tree_max_scalar_i,
  output logic signed [7:0]  mul_op_a_o,
  output logic signed [7:0]  mul_op_b_o,
  output logic signed [7:0]  lut_in_o,
  output logic signed [7:0]  out_lane_o,
  output logic signed [31:0] out_acc32_o
);

  // ---------------------------------------------------------------------------
  // 1. Helper Functions: Saturating Arithmetic, Nonlinear LUTs & Quantizer
  // ---------------------------------------------------------------------------
  function automatic logic signed [7:0] sat_int8(input logic signed [31:0] val);
    begin
      if (val > 32'sd127) begin
        sat_int8 = 8'sd127;
      end else if (val < -32'sd128) begin
        sat_int8 = -8'sd128;
      end else begin
        sat_int8 = $signed(val[7:0]);
      end
    end
  endfunction

  // Exact ReLU with -128 clamped to 0 so output is strictly in [0, +127]
  function automatic logic signed [7:0] relu_int8(input logic signed [7:0] x);
    begin
      if (x <= 8'sd0) begin
        relu_int8 = 8'sd0;
      end else begin
        relu_int8 = x;
      end
    end
  endfunction

  // For either activation f(x) - f(-x) = x. Store only the correction
  // to ReLU at each unsigned magnitude, including abs(INT8_MIN) = 128.
  // Each entry packs round(m*sigmoid(-m/64)) and round(m*Phi(-m/64)).
  function automatic logic [9:0] activation_correction(input logic [7:0] mag);
    case (mag)
      8'd0, 8'd1: activation_correction = {5'd0, 5'd0};
      8'd2, 8'd3: activation_correction = {5'd1, 5'd1};
      8'd4, 8'd5: activation_correction = {5'd2, 5'd2};
      8'd6, 8'd7: activation_correction = {5'd3, 5'd3};
      8'd8, 8'd9: activation_correction = {5'd4, 5'd4};
      8'd10: activation_correction = {5'd5, 5'd4};
      8'd11, 8'd12: activation_correction = {5'd5, 5'd5};
      8'd13: activation_correction = {5'd6, 5'd5};
      8'd14: activation_correction = {5'd6, 5'd6};
      8'd15, 8'd16: activation_correction = {5'd7, 5'd6};
      8'd17: activation_correction = {5'd7, 5'd7};
      8'd18, 8'd19: activation_correction = {5'd8, 5'd7};
      8'd20: activation_correction = {5'd8, 5'd8};
      8'd21, 8'd22, 8'd23: activation_correction = {5'd9, 5'd8};
      8'd24: activation_correction = {5'd10, 5'd8};
      8'd25, 8'd26: activation_correction = {5'd10, 5'd9};
      8'd27, 8'd28, 8'd29: activation_correction = {5'd11, 5'd9};
      8'd30, 8'd31, 8'd32, 8'd33: activation_correction = {5'd12, 5'd10};
      8'd34, 8'd35, 8'd36, 8'd37: activation_correction = {5'd13, 5'd10};
      8'd38, 8'd39, 8'd40, 8'd41, 8'd42: activation_correction = {5'd14, 5'd11};
      8'd43, 8'd44, 8'd45, 8'd46, 8'd47, 8'd48: activation_correction = {5'd15, 5'd11};
      8'd49, 8'd50, 8'd51, 8'd52, 8'd53, 8'd54, 8'd55, 8'd56: activation_correction = {5'd16, 5'd11};
      8'd57, 8'd58, 8'd59: activation_correction = {5'd17, 5'd11};
      8'd60, 8'd61, 8'd62, 8'd63, 8'd64, 8'd65, 8'd66, 8'd67, 8'd68: activation_correction = {5'd17, 5'd10};
      8'd69, 8'd70: activation_correction = {5'd18, 5'd10};
      8'd71, 8'd72, 8'd73, 8'd74, 8'd75, 8'd76, 8'd77, 8'd78, 8'd79: activation_correction = {5'd18, 5'd9};
      8'd80, 8'd81, 8'd82, 8'd83, 8'd84, 8'd85, 8'd86, 8'd87: activation_correction = {5'd18, 5'd8};
      8'd88, 8'd89, 8'd90, 8'd91, 8'd92, 8'd93, 8'd94, 8'd95: activation_correction = {5'd18, 5'd7};
      8'd96: activation_correction = {5'd18, 5'd6};
      8'd97, 8'd98, 8'd99, 8'd100, 8'd101, 8'd102, 8'd103: activation_correction = {5'd17, 5'd6};
      8'd104, 8'd105, 8'd106, 8'd107, 8'd108, 8'd109, 8'd110, 8'd111: activation_correction = {5'd17, 5'd5};
      8'd112, 8'd113: activation_correction = {5'd17, 5'd4};
      8'd114, 8'd115, 8'd116, 8'd117, 8'd118, 8'd119, 8'd120, 8'd121: activation_correction = {5'd16, 5'd4};
      8'd122, 8'd123, 8'd124, 8'd125: activation_correction = {5'd16, 5'd3};
      8'd126, 8'd127, 8'd128: activation_correction = {5'd15, 5'd3};
      default: activation_correction = 10'd0;
    endcase
  endfunction

  function automatic logic signed [7:0] nonlinear_int8(input logic signed [7:0] x, input logic gelu);
    logic [7:0] mag;
    logic [9:0] correction;
    logic signed [7:0] positive, delta;
    begin
      mag = x[7] ? -$unsigned(x) : $unsigned(x);
      correction = activation_correction(mag);
      delta = $signed({3'b0, gelu ? correction[4:0] : correction[9:5]});
      positive = x[7] ? 8'sd0 : x;
      nonlinear_int8 = positive - delta;
    end
  endfunction

  // Softmax EXP_LUT: Hardware 8-Segment LUT + Linear Interpolation for exp(x)
  function automatic logic signed [7:0] exp_lut_int8(input logic signed [7:0] x);
    logic [5:0]         neg_x;
    logic [2:0]         seg;
    logic signed [15:0] frac_s;
    logic signed [15:0] base_val, delta_val, interp;
    begin
      if (x >= 8'sd0) begin
        exp_lut_int8 = 8'sd127;
      end else if (x <= -8'sd64) begin
        exp_lut_int8 = 8'sd1;
      end else begin
        neg_x  = -x[5:0];
        seg    = neg_x[5:3];
        frac_s = $signed({13'd0, neg_x[2:0]});
        case (seg)
          3'd0: begin base_val = 16'sd127; delta_val = (frac_s <<< 2); end
          3'd1: begin base_val = 16'sd95;  delta_val = (frac_s <<< 1) + frac_s; end
          3'd2: begin base_val = 16'sd71;  delta_val = (frac_s <<< 1); end
          3'd3: begin base_val = 16'sd55;  delta_val = (frac_s <<< 1); end
          3'd4: begin base_val = 16'sd39;  delta_val = frac_s; end
          3'd5: begin base_val = 16'sd31;  delta_val = frac_s; end
          3'd6: begin base_val = 16'sd23;  delta_val = frac_s; end
          default: begin base_val = 16'sd15; delta_val = frac_s; end
        endcase
        interp       = base_val - delta_val;
        exp_lut_int8 = sat_int8({{16{interp[15]}}, interp});
      end
    end
  endfunction

  // RMSNorm RSQRT_LUT: Hardware 8-Segment LUT + Linear Interpolation for 1/sqrt(|x|+eps)
  function automatic logic signed [7:0] rsqrt_lut_int8(input logic signed [7:0] x);
    logic [6:0]         abs_x;
    logic [2:0]         seg;
    logic signed [15:0] frac_s;
    logic signed [15:0] base_val, delta_val, interp;
    begin
      abs_x  = (x < 8'sd0) ? ((x == -8'sd128) ? 7'd127 : -x[6:0]) : x[6:0];
      seg    = abs_x[6:4];
      frac_s = $signed({12'd0, abs_x[3:0]});
      case (seg)
        3'd0: begin base_val = 16'sd127; delta_val = (frac_s <<< 1) + frac_s; end
        3'd1: begin base_val = 16'sd79;  delta_val = (frac_s <<< 1); end
        3'd2: begin base_val = 16'sd55;  delta_val = frac_s; end
        3'd3: begin base_val = 16'sd43;  delta_val = frac_s; end
        3'd4: begin base_val = 16'sd35;  delta_val = 16'sd0; end
        3'd5: begin base_val = 16'sd31;  delta_val = 16'sd0; end
        3'd6: begin base_val = 16'sd28;  delta_val = 16'sd0; end
        default: begin base_val = 16'sd25; delta_val = 16'sd0; end
      endcase
      interp         = base_val - (delta_val >>> 1);
      rsqrt_lut_int8 = sat_int8({{16{interp[15]}}, interp});
    end
  endfunction

  // Dynamic Quantizer / Scaler with Deterministic Rounding to INT8, INT8_RNE, or FP8 (E4M3)
  // Constant-shift decomposition (shamt in 0..7): eliminates 33-bit variable barrel shifters.
  function automatic logic signed [7:0] quant_scale_elem(
    input logic signed [31:0] raw_val,
    input logic [2:0]         shamt,
    input logic [3:0]         pmode
  );
    logic signed [32:0] q_base;
    logic               half_bit;
    logic               low_zero;
    logic               quot_lsb_even;
    logic               is_exact_tie;
    logic               inc;
    logic signed [32:0] rounded;
    logic signed [7:0]  q_int8;
    begin
      case (shamt)
        3'd0: begin
          q_base        = {raw_val[31], raw_val};
          half_bit      = 1'b0;
          low_zero      = 1'b1;
          quot_lsb_even = ~raw_val[0];
        end
        3'd1: begin
          q_base        = {{2{raw_val[31]}}, raw_val[31:1]};
          half_bit      = raw_val[0];
          low_zero      = 1'b1;
          quot_lsb_even = ~raw_val[1];
        end
        3'd2: begin
          q_base        = {{3{raw_val[31]}}, raw_val[31:2]};
          half_bit      = raw_val[1];
          low_zero      = (raw_val[0] == 1'b0);
          quot_lsb_even = ~raw_val[2];
        end
        3'd3: begin
          q_base        = {{4{raw_val[31]}}, raw_val[31:3]};
          half_bit      = raw_val[2];
          low_zero      = (raw_val[1:0] == 2'd0);
          quot_lsb_even = ~raw_val[3];
        end
        3'd4: begin
          q_base        = {{5{raw_val[31]}}, raw_val[31:4]};
          half_bit      = raw_val[3];
          low_zero      = (raw_val[2:0] == 3'd0);
          quot_lsb_even = ~raw_val[4];
        end
        3'd5: begin
          q_base        = {{6{raw_val[31]}}, raw_val[31:5]};
          half_bit      = raw_val[4];
          low_zero      = (raw_val[3:0] == 4'd0);
          quot_lsb_even = ~raw_val[5];
        end
        3'd6: begin
          q_base        = {{7{raw_val[31]}}, raw_val[31:6]};
          half_bit      = raw_val[5];
          low_zero      = (raw_val[4:0] == 5'd0);
          quot_lsb_even = ~raw_val[6];
        end
        default: begin // 3'd7
          q_base        = {{8{raw_val[31]}}, raw_val[31:7]};
          half_bit      = raw_val[6];
          low_zero      = (raw_val[5:0] == 6'd0);
          quot_lsb_even = ~raw_val[7];
        end
      endcase
      is_exact_tie = half_bit && low_zero;
      inc          = half_bit && !((pmode == groq_pkg::PREC_INT8_RNE) && is_exact_tie && quot_lsb_even);
      rounded      = q_base + (inc ? 33'sd1 : 33'sd0);
      if (rounded > 33'sd127)       q_int8 = 8'sd127;
      else if (rounded < -33'sd128) q_int8 = -8'sd128;
      else                          q_int8 = $signed(rounded[7:0]);
      if (pmode == groq_pkg::PREC_FP8_E4M3) begin
        if (q_int8 == 8'sd127)     quant_scale_elem = 8'sd126;
        else if (q_int8 == -8'sd1) quant_scale_elem = -8'sd2;
        else                       quant_scale_elem = q_int8;
      end else begin
        quant_scale_elem = q_int8;
      end
    end
  endfunction

  logic signed [7:0]  silu_val;
  logic signed [15:0] mul_prod;

  always_comb begin
    lut_in_o = is_lut_op_i ? in_a_i : 8'sd0;
    silu_val = nonlinear_int8(lut_in_o, (vxm_op_i == groq_pkg::VXM_GELU));
    if (is_mul_op_i) begin
      mul_op_a_o = (vxm_op_i == groq_pkg::VXM_SWIGLU) ? silu_val : in_a_i;
      mul_op_b_o = in_b_i;
    end else begin
      mul_op_a_o = 8'sd0;
      mul_op_b_o = 8'sd0;
    end
  end

  groq_vxm_mul8s u_vxm_mul (
    .a (mul_op_a_o),
    .b (mul_op_b_o),
    .p (mul_prod)
  );

  always_comb begin
    out_lane_o  = 8'sd0;
    out_acc32_o = 32'sd0;
    if (op_valid_i) begin
      unique case (vxm_op_i)
        groq_pkg::VXM_NOP: begin
          out_lane_o  = 8'sd0;
          out_acc32_o = in_acc32_i;
        end
        groq_pkg::VXM_ADD: begin
          out_acc32_o = {{24{in_a_i[7]}}, in_a_i} + {{24{in_b_i[7]}}, in_b_i};
          out_lane_o  = sat_int8(out_acc32_o);
        end
        groq_pkg::VXM_SUB: begin
          out_acc32_o = {{24{in_a_i[7]}}, in_a_i} - {{24{in_b_i[7]}}, in_b_i};
          out_lane_o  = sat_int8(out_acc32_o);
        end
        groq_pkg::VXM_MUL: begin
          out_acc32_o = {{16{mul_prod[15]}}, mul_prod};
          out_lane_o  = sat_int8(out_acc32_o);
        end
        groq_pkg::VXM_FMA: begin
          out_acc32_o = {{16{mul_prod[15]}}, mul_prod} +
                        (use_accum_32b_i ? in_acc32_i : {{24{in_c_i[7]}}, in_c_i});
          out_lane_o  = sat_int8(out_acc32_o);
        end
        groq_pkg::VXM_MAX_ELEM: begin
          out_lane_o  = (in_a_i >= in_b_i) ? in_a_i : in_b_i;
          out_acc32_o = {{24{out_lane_o[7]}}, out_lane_o};
        end
        groq_pkg::VXM_MIN_ELEM: begin
          out_lane_o  = (in_a_i <= in_b_i) ? in_a_i : in_b_i;
          out_acc32_o = {{24{out_lane_o[7]}}, out_lane_o};
        end
        groq_pkg::VXM_RELU: begin
          out_lane_o  = relu_int8(in_a_i);
          out_acc32_o = {{24{out_lane_o[7]}}, out_lane_o};
        end
        groq_pkg::VXM_SILU: begin
          out_lane_o  = silu_val;
          out_acc32_o = {{24{out_lane_o[7]}}, out_lane_o};
        end
        groq_pkg::VXM_SWIGLU: begin
          out_acc32_o = $signed({{16{mul_prod[15]}}, mul_prod}) >>> 6;
          out_lane_o  = sat_int8(out_acc32_o);
        end
        groq_pkg::VXM_GELU: begin
          out_lane_o  = silu_val;
          out_acc32_o = {{24{out_lane_o[7]}}, out_lane_o};
        end
        groq_pkg::VXM_EXP_LUT: begin
          out_lane_o  = exp_lut_int8(lut_in_o);
          out_acc32_o = {{24{out_lane_o[7]}}, out_lane_o};
        end
        groq_pkg::VXM_RSQRT_LUT: begin
          out_lane_o  = rsqrt_lut_int8(lut_in_o);
          out_acc32_o = {{24{out_lane_o[7]}}, out_lane_o};
        end
        groq_pkg::VXM_REDUCE_SUM: begin
          out_acc32_o = {{16{tree_sum_scalar_i[15]}}, tree_sum_scalar_i};
          out_lane_o  = sat_int8(out_acc32_o);
        end
        groq_pkg::VXM_REDUCE_MAX: begin
          out_lane_o  = tree_max_scalar_i;
          out_acc32_o = {{24{tree_max_scalar_i[7]}}, tree_max_scalar_i};
        end
        groq_pkg::VXM_QUANT_SCALE: begin
          out_acc32_o = use_accum_32b_i ? in_acc32_i : {{24{in_a_i[7]}}, in_a_i};
          if (use_accum_32b_i && prec_mode_i == groq_pkg::PREC_ACC_BYTE)
            out_lane_o = in_acc32_i[8*quant_shift_i[1:0] +: 8];
          else
            out_lane_o = quant_scale_elem(out_acc32_o, quant_shift_i, prec_mode_i);
        end
        default: begin
          out_lane_o  = 8'sd0;
          out_acc32_o = 32'sd0;
        end
      endcase
    end
  end
endmodule : groq_vxm_lane
/* verilator lint_on DECLFILENAME */

module groq_vxm_slice #(
  parameter int P_LANES        = groq_pkg::SUPERLANE_LANES, // 16 lanes
  parameter int P_ELEM_BITS    = groq_pkg::ELEM_BITS,       // 8-bit element
  parameter int P_STREAM_WIDTH = groq_pkg::STREAM_WIDTH,    // 128-bit superlane
  parameter bit P_PIPE_STAGE   = 1'b0                       // 0=1-cyc legacy, 1=2-cyc high-Fmax II=1
) (
  input  logic                        clk,
  input  logic                        rst_n,

  // VLIW Dispatch Control & Precision Mode
  input  logic                        op_valid_i,
  input  logic [3:0]                  vxm_op_i,
  input  logic [3:0]                  prec_mode_i,
  input  logic [2:0]                  quant_shift_i,
  input  logic                        use_accum_32b_i,

  // 16-Lane Spatial Stream Operands (128-bit each = 16 x 8-bit signed)
  input  logic [P_STREAM_WIDTH-1:0]   stream_a_i,
  input  logic [P_STREAM_WIDTH-1:0]   stream_b_i,
  input  logic [P_STREAM_WIDTH-1:0]   stream_c_i,
  input  logic [P_LANES*32-1:0]       accum_32b_in_i,

  // Registered Spatial Stream Output & Wide Accumulator Output
  output logic                        stream_out_valid_o,
  output logic [P_STREAM_WIDTH-1:0]   stream_out_data_o,
  output logic [P_LANES*32-1:0]       accum_32b_out_o,

  // Combinational Immediate Output & Exact Tree Reduction Scalars
  output logic [P_STREAM_WIDTH-1:0]   vxm_comb_data_o,
  output logic signed [15:0]          reduce_sum_scalar_o,
  output logic signed [7:0]           reduce_max_scalar_o,

  // Power Gating Telemetry
  output logic                        mul_gate_active_o,
  output logic                        lut_gate_active_o
);

  // ---------------------------------------------------------------------------
  // 2. Unpack 16 Lanes & Operand Isolation Power Gating
  // ---------------------------------------------------------------------------
  logic signed [7:0]  in_a     [0:P_LANES-1];
  logic signed [7:0]  in_b     [0:P_LANES-1];
  logic signed [7:0]  in_c     [0:P_LANES-1];
  logic signed [31:0] in_acc32 [0:P_LANES-1];

  logic is_mul_op;
  logic is_lut_op;

  assign is_mul_op = op_valid_i && (
    (vxm_op_i == groq_pkg::VXM_MUL)    ||
    (vxm_op_i == groq_pkg::VXM_FMA)    ||
    (vxm_op_i == groq_pkg::VXM_SWIGLU)
  );
  assign is_lut_op = op_valid_i && (
    (vxm_op_i == groq_pkg::VXM_SILU)      ||
    (vxm_op_i == groq_pkg::VXM_SWIGLU)    ||
    (vxm_op_i == groq_pkg::VXM_GELU)      ||
    (vxm_op_i == groq_pkg::VXM_EXP_LUT)   ||
    (vxm_op_i == groq_pkg::VXM_RSQRT_LUT)
  );

  assign mul_gate_active_o = ~is_mul_op;
  assign lut_gate_active_o = ~is_lut_op;

  always_comb begin
    for (int i = 0; i < P_LANES; i++) begin
      in_a[i]     = $signed(stream_a_i[i*P_ELEM_BITS +: P_ELEM_BITS]);
      in_b[i]     = $signed(stream_b_i[i*P_ELEM_BITS +: P_ELEM_BITS]);
      in_c[i]     = $signed(stream_c_i[i*P_ELEM_BITS +: P_ELEM_BITS]);
      in_acc32[i] = $signed(accum_32b_in_i[i*32 +: 32]);
    end
  end

  // ---------------------------------------------------------------------------
  // 3-5. Execution Datapath: Legacy 1-Cycle vs. High-Fmax 2-Stage Pipeline (II=1)
  // ---------------------------------------------------------------------------
  if (!P_PIPE_STAGE) begin : gen_vxm_1stage
    logic signed [15:0] tree_sum_scalar;
    logic signed [7:0]  tree_max_scalar;

    if (P_LANES == 16) begin : gen_reduce16
      groq_vxm_reduce16 u_reduce16 (
        .stream_a_i (stream_a_i),
        .sum_o      (tree_sum_scalar),
        .max_o      (tree_max_scalar)
      );
    end else begin : gen_reduce_generic
      always_comb begin
        tree_sum_scalar = 16'sd0;
        tree_max_scalar = in_a[0];
        for (int k = 0; k < P_LANES; k++) begin
          tree_sum_scalar = tree_sum_scalar + {{8{in_a[k][7]}}, in_a[k]};
          if (in_a[k] > tree_max_scalar) tree_max_scalar = in_a[k];
        end
      end
    end

    assign reduce_sum_scalar_o = tree_sum_scalar;
    assign reduce_max_scalar_o = tree_max_scalar;

    logic signed [7:0]  unused_mul_op_a       [0:P_LANES-1];
    logic signed [7:0]  unused_mul_op_b       [0:P_LANES-1];
    logic signed [7:0]  unused_lut_in         [0:P_LANES-1];
    logic signed [7:0]  out_lane_comb  [0:P_LANES-1];
    logic signed [31:0] out_acc32_comb [0:P_LANES-1];

    for (genvar gi = 0; gi < P_LANES; gi++) begin : gen_vxm_lane
      groq_vxm_lane u_lane (
        .op_valid_i        (op_valid_i),
        .is_mul_op_i       (is_mul_op),
        .is_lut_op_i       (is_lut_op),
        .vxm_op_i          (vxm_op_i),
        .prec_mode_i       (prec_mode_i),
        .quant_shift_i     (quant_shift_i),
        .use_accum_32b_i   (use_accum_32b_i),
        .in_a_i            (in_a[gi]),
        .in_b_i            (in_b[gi]),
        .in_c_i            (in_c[gi]),
        .in_acc32_i        (in_acc32[gi]),
        .tree_sum_scalar_i (tree_sum_scalar),
        .tree_max_scalar_i (tree_max_scalar),
        .mul_op_a_o        (unused_mul_op_a[gi]),
        .mul_op_b_o        (unused_mul_op_b[gi]),
        .lut_in_o          (unused_lut_in[gi]),
        .out_lane_o        (out_lane_comb[gi]),
        .out_acc32_o       (out_acc32_comb[gi])
      );
      assign vxm_comb_data_o[gi*P_ELEM_BITS +: P_ELEM_BITS] = out_lane_comb[gi];
    end

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        stream_out_valid_o <= 1'b0;
        stream_out_data_o  <= '0;
        accum_32b_out_o    <= '0;
      end else begin
        stream_out_valid_o <= op_valid_i && (vxm_op_i != groq_pkg::VXM_NOP);
        if (op_valid_i && (vxm_op_i != groq_pkg::VXM_NOP)) begin
          stream_out_data_o <= vxm_comb_data_o;
          for (int i = 0; i < P_LANES; i++) begin
            accum_32b_out_o[i*32 +: 32] <= out_acc32_comb[i];
          end
        end
      end
    end
  end else begin : gen_vxm_2stage
    // High-Fmax 2-Stage Pipelined VXM (II=1, 2-cycle latency):
    //   Stage 1: Nonlinear LUTs (SiLU/GELU/EXP/RSQRT), Quant shift/tie pre-calc,
    //            and 16->4 reduction levels 1-2.
    //   Stage 2: 8x8 signed multiplier (MUL/FMA/SWIGLU), 4->1 reduction finish,
    //            33b rounding increment + saturation, and final output mux.
    logic               s1_valid_q;
    logic               s1_is_mul_q;
    logic [3:0]         s1_op_q;
    logic [3:0]         s1_prec_q;
    logic               s1_use_acc_q;
    logic signed [7:0]  s1_a_q        [0:P_LANES-1];
    logic signed [7:0]  s1_b_q        [0:P_LANES-1];
    logic signed [7:0]  s1_c_q        [0:P_LANES-1];
    logic signed [31:0] s1_acc32_q    [0:P_LANES-1];
    logic signed [7:0]  s1_nl_q       [0:P_LANES-1];
    logic [6:0]         s1_exp_q      [0:P_LANES-1];
    logic [6:0]         s1_rsqrt_q    [0:P_LANES-1];
    logic signed [31:0] s1_qbase_q    [0:P_LANES-1];
    logic               s1_qinc_q     [0:P_LANES-1];
    logic signed [7:0]  s1_accbyte_q  [0:P_LANES-1];
    logic signed [15:0] s1_sum_l2_q   [0:3];
    logic signed [7:0]  s1_max_l2_q   [0:3];

    // Stage 1 combinational pre-computation per lane
    logic signed [7:0]  s1_nl_c       [0:P_LANES-1];
    logic [6:0]         s1_exp_c      [0:P_LANES-1];
    logic [6:0]         s1_rsqrt_c    [0:P_LANES-1];
    logic signed [31:0] s1_qbase_c    [0:P_LANES-1];
    logic               s1_qinc_c     [0:P_LANES-1];
    logic signed [7:0]  s1_accbyte_c  [0:P_LANES-1];

    for (genvar gi = 0; gi < P_LANES; gi++) begin : gen_s1_lane
      groq_vxm_lane_s1 u_s1 (
        .is_lut_op_i     (is_lut_op),
        .vxm_op_i        (vxm_op_i),
        .prec_mode_i     (prec_mode_i),
        .quant_shift_i   (quant_shift_i),
        .use_accum_32b_i (use_accum_32b_i),
        .in_a_i          (in_a[gi]),
        .in_acc32_i      (in_acc32[gi]),
        .nl_o            (s1_nl_c[gi]),
        .exp_o           (s1_exp_c[gi]),
        .rsqrt_o         (s1_rsqrt_c[gi]),
        .q_base_o        (s1_qbase_c[gi]),
        .q_inc_o         (s1_qinc_c[gi]),
        .acc_byte_o      (s1_accbyte_c[gi])
      );
    end

    // Stage 1: 16->4 reduction levels 1-2
    logic signed [15:0] red_sum_l1 [0:7];
    logic signed [15:0] red_sum_l2 [0:3];
    logic signed [7:0]  red_max_l1 [0:7];
    logic signed [7:0]  red_max_l2 [0:3];
    always_comb begin
      for (int k = 0; k < 8; k++) begin
        red_sum_l1[k] = {{8{in_a[2*k][7]}}, in_a[2*k]} + {{8{in_a[2*k+1][7]}}, in_a[2*k+1]};
        red_max_l1[k] = (in_a[2*k] >= in_a[2*k+1]) ? in_a[2*k] : in_a[2*k+1];
      end
      for (int k = 0; k < 4; k++) begin
        red_sum_l2[k] = red_sum_l1[2*k] + red_sum_l1[2*k+1];
        red_max_l2[k] = (red_max_l1[2*k] >= red_max_l1[2*k+1]) ? red_max_l1[2*k] : red_max_l1[2*k+1];
      end
    end

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        s1_valid_q   <= 1'b0;
        s1_is_mul_q  <= 1'b0;
        s1_op_q      <= 4'd0;
        s1_prec_q    <= 4'd0;
        s1_use_acc_q <= 1'b0;
        for (int i = 0; i < P_LANES; i++) begin
          s1_a_q[i]       <= 8'sd0;
          s1_b_q[i]       <= 8'sd0;
          s1_c_q[i]       <= 8'sd0;
          s1_acc32_q[i]   <= 32'sd0;
          s1_nl_q[i]      <= 8'sd0;
          s1_exp_q[i]     <= 7'd0;
          s1_rsqrt_q[i]   <= 7'd0;
          s1_qbase_q[i]   <= 32'sd0;
          s1_qinc_q[i]    <= 1'b0;
          s1_accbyte_q[i] <= 8'sd0;
        end
        for (int k = 0; k < 4; k++) begin
          s1_sum_l2_q[k] <= 16'sd0;
          s1_max_l2_q[k] <= 8'sd0;
        end
      end else begin
        s1_valid_q   <= op_valid_i;
        s1_is_mul_q  <= is_mul_op;
        s1_op_q      <= vxm_op_i;
        s1_prec_q    <= prec_mode_i;
        s1_use_acc_q <= use_accum_32b_i;
        for (int i = 0; i < P_LANES; i++) begin
          s1_a_q[i]       <= in_a[i];
          s1_b_q[i]       <= in_b[i];
          s1_c_q[i]       <= in_c[i];
          s1_acc32_q[i]   <= in_acc32[i];
          s1_nl_q[i]      <= s1_nl_c[i];
          s1_exp_q[i]     <= s1_exp_c[i];
          s1_rsqrt_q[i]   <= s1_rsqrt_c[i];
          s1_qbase_q[i]   <= s1_qbase_c[i];
          s1_qinc_q[i]    <= s1_qinc_c[i];
          s1_accbyte_q[i] <= s1_accbyte_c[i];
        end
        for (int k = 0; k < 4; k++) begin
          s1_sum_l2_q[k] <= red_sum_l2[k];
          s1_max_l2_q[k] <= red_max_l2[k];
        end
      end
    end

    // Stage 2: 4->1 reduction finish (2 levels)
    logic signed [15:0] s2_sum_l3 [0:1];
    logic signed [7:0]  s2_max_l3 [0:1];
    logic signed [15:0] s2_tree_sum;
    logic signed [7:0]  s2_tree_max;
    always_comb begin
      s2_sum_l3[0] = s1_sum_l2_q[0] + s1_sum_l2_q[1];
      s2_sum_l3[1] = s1_sum_l2_q[2] + s1_sum_l2_q[3];
      s2_tree_sum  = s2_sum_l3[0] + s2_sum_l3[1];
      s2_max_l3[0] = (s1_max_l2_q[0] >= s1_max_l2_q[1]) ? s1_max_l2_q[0] : s1_max_l2_q[1];
      s2_max_l3[1] = (s1_max_l2_q[2] >= s1_max_l2_q[3]) ? s1_max_l2_q[2] : s1_max_l2_q[3];
      s2_tree_max  = (s2_max_l3[0] >= s2_max_l3[1]) ? s2_max_l3[0] : s2_max_l3[1];
    end

    assign reduce_sum_scalar_o = s2_tree_sum;
    assign reduce_max_scalar_o = s2_tree_max;

    logic signed [7:0]  s2_out_lane  [0:P_LANES-1];
    logic signed [31:0] s2_out_acc32 [0:P_LANES-1];

    for (genvar gi = 0; gi < P_LANES; gi++) begin : gen_s2_lane
      groq_vxm_lane_s2 u_s2 (
        .op_valid_i        (s1_valid_q),
        .is_mul_op_i       (s1_is_mul_q),
        .vxm_op_i          (s1_op_q),
        .prec_mode_i       (s1_prec_q),
        .use_accum_32b_i   (s1_use_acc_q),
        .in_a_i            (s1_a_q[gi]),
        .in_b_i            (s1_b_q[gi]),
        .in_c_i            (s1_c_q[gi]),
        .in_acc32_i        (s1_acc32_q[gi]),
        .nl_i              (s1_nl_q[gi]),
        .exp_i             (s1_exp_q[gi]),
        .rsqrt_i           (s1_rsqrt_q[gi]),
        .q_base_i          (s1_qbase_q[gi]),
        .q_inc_i           (s1_qinc_q[gi]),
        .acc_byte_i        (s1_accbyte_q[gi]),
        .tree_sum_scalar_i (s2_tree_sum),
        .tree_max_scalar_i (s2_tree_max),
        .out_lane_o        (s2_out_lane[gi]),
        .out_acc32_o       (s2_out_acc32[gi])
      );
      assign vxm_comb_data_o[gi*P_ELEM_BITS +: P_ELEM_BITS] = s2_out_lane[gi];
    end

    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        stream_out_valid_o <= 1'b0;
        stream_out_data_o  <= '0;
        accum_32b_out_o    <= '0;
      end else begin
        stream_out_valid_o <= s1_valid_q && (s1_op_q != groq_pkg::VXM_NOP);
        if (s1_valid_q && (s1_op_q != groq_pkg::VXM_NOP)) begin
          stream_out_data_o <= vxm_comb_data_o;
          for (int i = 0; i < P_LANES; i++) begin
            accum_32b_out_o[i*32 +: 32] <= s2_out_acc32[i];
          end
        end
      end
    end
  end

  // ===========================================================================
  // 6. Formal Verification Proofs (Yosys 0.60 Bounded Model Check)
  // ===========================================================================
`ifdef FORMAL
  if (!P_PIPE_STAGE) begin : gen_formal_1stage
    logic               formal_all_equal;
    logic               formal_max_exists;
    logic signed [15:0] formal_add_sum [0:P_LANES-1];

    always_comb begin
      formal_all_equal  = 1'b1;
      formal_max_exists = 1'b0;
      for (int i = 0; i < P_LANES; i++) begin
        formal_add_sum[i] = {{8{in_a[i][7]}}, in_a[i]} + {{8{in_b[i][7]}}, in_b[i]};
        if (in_a[i] != in_a[0]) begin
          formal_all_equal = 1'b0;
        end
        if (reduce_max_scalar_o == in_a[i]) begin
          formal_max_exists = 1'b1;
        end
      end

      // Proof 1: ReLU Non-Negativity, Identity on Non-Negative, & Monotonicity
      if (op_valid_i && (vxm_op_i == groq_pkg::VXM_RELU)) begin
        for (int i = 0; i < P_LANES; i++) begin
          assert ($signed(vxm_comb_data_o[i*8 +: 8]) >= 8'sd0);
          if (in_a[i] >= 8'sd0) begin
            assert ($signed(vxm_comb_data_o[i*8 +: 8]) == in_a[i]);
          end else begin
            assert ($signed(vxm_comb_data_o[i*8 +: 8]) == 8'sd0);
          end
        end
        if (in_a[0] <= in_a[1]) begin
          assert ($signed(vxm_comb_data_o[0 +: 8]) <= $signed(vxm_comb_data_o[8 +: 8]));
        end
      end

      // Proof 2: Reduction Max Dominance & Witness Existence Theorem
      for (int i = 0; i < P_LANES; i++) begin
        assert (reduce_max_scalar_o >= in_a[i]);
      end
      assert (formal_max_exists == 1'b1);
      if (op_valid_i && (vxm_op_i == groq_pkg::VXM_REDUCE_MAX)) begin
        for (int i = 0; i < P_LANES; i++) begin
          assert ($signed(vxm_comb_data_o[i*8 +: 8]) == reduce_max_scalar_o);
          assert ($signed(vxm_comb_data_o[i*8 +: 8]) >= in_a[i]);
        end
      end

      // Proof 3: Reduction Sum Identity (if all 16 lanes == v, tree sum == 16 * v)
      if (formal_all_equal) begin
        assert (reduce_sum_scalar_o == ({{8{in_a[0][7]}}, in_a[0]} <<< 4));
      end

      // Proof 4: Saturation Bounds under VXM_ADD (No Wrap-Around on Overflow/Underflow)
      if (op_valid_i && (vxm_op_i == groq_pkg::VXM_ADD)) begin
        for (int i = 0; i < P_LANES; i++) begin
          if (formal_add_sum[i] > 16'sd127) begin
            assert ($signed(vxm_comb_data_o[i*8 +: 8]) == 8'sd127);
          end else if (formal_add_sum[i] < -16'sd128) begin
            assert ($signed(vxm_comb_data_o[i*8 +: 8]) == -8'sd128);
          end else begin
            assert ($signed(vxm_comb_data_o[i*8 +: 8]) == (in_a[i] + in_b[i]));
          end
        end
      end

      // Proof 5: Operand Isolation Power Gating Invariant
      if (!op_valid_i || (vxm_op_i == groq_pkg::VXM_ADD) || (vxm_op_i == groq_pkg::VXM_SUB)) begin
        assert (mul_gate_active_o == 1'b1);
        assert (lut_gate_active_o == 1'b1);
        assert (gen_vxm_1stage.unused_mul_op_a[0] == 8'sd0 && gen_vxm_1stage.unused_mul_op_b[0] == 8'sd0 && gen_vxm_1stage.unused_lut_in[0] == 8'sd0);
      end

      // Proof 6 (BUG-LIT-005): IEEE 754-2019 Round-to-Nearest-Even (PREC_INT8_RNE) Exact-Tie Evenness
      if (op_valid_i && (vxm_op_i == groq_pkg::VXM_QUANT_SCALE) &&
          !use_accum_32b_i && (quant_shift_i == 3'd1) && (prec_mode_i == groq_pkg::PREC_INT8_RNE)) begin
        if (in_a[0][0] == 1'b1) begin
          assert (vxm_comb_data_o[0] == 1'b0);
        end
      end
    end
  end
`endif

endmodule : groq_vxm_slice

/* verilator lint_off DECLFILENAME */
module groq_vxm_lane_s1 (
  input  logic               is_lut_op_i,
  input  logic [3:0]         vxm_op_i,
  input  logic [3:0]         prec_mode_i,
  input  logic [2:0]         quant_shift_i,
  input  logic               use_accum_32b_i,
  input  logic signed [7:0]  in_a_i,
  input  logic signed [31:0] in_acc32_i,
  output logic signed [7:0]  nl_o,
  output logic [6:0]         exp_o,
  output logic [6:0]         rsqrt_o,
  output logic signed [31:0] q_base_o,
  output logic               q_inc_o,
  output logic signed [7:0]  acc_byte_o
);

  function automatic logic signed [7:0] sat_int8_s1(input logic signed [31:0] val);
    if (val > 32'sd127) sat_int8_s1 = 8'sd127;
    else if (val < -32'sd128) sat_int8_s1 = -8'sd128;
    else sat_int8_s1 = $signed(val[7:0]);
  endfunction

  function automatic logic [9:0] act_corr_s1(input logic [7:0] mag);
    case (mag)
      8'd0, 8'd1: act_corr_s1 = {5'd0, 5'd0};
      8'd2, 8'd3: act_corr_s1 = {5'd1, 5'd1};
      8'd4, 8'd5: act_corr_s1 = {5'd2, 5'd2};
      8'd6, 8'd7: act_corr_s1 = {5'd3, 5'd3};
      8'd8, 8'd9: act_corr_s1 = {5'd4, 5'd4};
      8'd10: act_corr_s1 = {5'd5, 5'd4};
      8'd11, 8'd12: act_corr_s1 = {5'd5, 5'd5};
      8'd13: act_corr_s1 = {5'd6, 5'd5};
      8'd14: act_corr_s1 = {5'd6, 5'd6};
      8'd15, 8'd16: act_corr_s1 = {5'd7, 5'd6};
      8'd17: act_corr_s1 = {5'd7, 5'd7};
      8'd18, 8'd19: act_corr_s1 = {5'd8, 5'd7};
      8'd20: act_corr_s1 = {5'd8, 5'd8};
      8'd21, 8'd22, 8'd23: act_corr_s1 = {5'd9, 5'd8};
      8'd24: act_corr_s1 = {5'd10, 5'd8};
      8'd25, 8'd26: act_corr_s1 = {5'd10, 5'd9};
      8'd27, 8'd28, 8'd29: act_corr_s1 = {5'd11, 5'd9};
      8'd30, 8'd31, 8'd32, 8'd33: act_corr_s1 = {5'd12, 5'd10};
      8'd34, 8'd35, 8'd36, 8'd37: act_corr_s1 = {5'd13, 5'd10};
      8'd38, 8'd39, 8'd40, 8'd41, 8'd42: act_corr_s1 = {5'd14, 5'd11};
      8'd43, 8'd44, 8'd45, 8'd46, 8'd47, 8'd48: act_corr_s1 = {5'd15, 5'd11};
      8'd49, 8'd50, 8'd51, 8'd52, 8'd53, 8'd54, 8'd55, 8'd56: act_corr_s1 = {5'd16, 5'd11};
      8'd57, 8'd58, 8'd59: act_corr_s1 = {5'd17, 5'd11};
      8'd60, 8'd61, 8'd62, 8'd63, 8'd64, 8'd65, 8'd66, 8'd67, 8'd68: act_corr_s1 = {5'd17, 5'd10};
      8'd69, 8'd70: act_corr_s1 = {5'd18, 5'd10};
      8'd71, 8'd72, 8'd73, 8'd74, 8'd75, 8'd76, 8'd77, 8'd78, 8'd79: act_corr_s1 = {5'd18, 5'd9};
      8'd80, 8'd81, 8'd82, 8'd83, 8'd84, 8'd85, 8'd86, 8'd87: act_corr_s1 = {5'd18, 5'd8};
      8'd88, 8'd89, 8'd90, 8'd91, 8'd92, 8'd93, 8'd94, 8'd95: act_corr_s1 = {5'd18, 5'd7};
      8'd96: act_corr_s1 = {5'd18, 5'd6};
      8'd97, 8'd98, 8'd99, 8'd100, 8'd101, 8'd102, 8'd103: act_corr_s1 = {5'd17, 5'd6};
      8'd104, 8'd105, 8'd106, 8'd107, 8'd108, 8'd109, 8'd110, 8'd111: act_corr_s1 = {5'd17, 5'd5};
      8'd112, 8'd113: act_corr_s1 = {5'd17, 5'd4};
      8'd114, 8'd115, 8'd116, 8'd117, 8'd118, 8'd119, 8'd120, 8'd121: act_corr_s1 = {5'd16, 5'd4};
      8'd122, 8'd123, 8'd124, 8'd125: act_corr_s1 = {5'd16, 5'd3};
      8'd126, 8'd127, 8'd128: act_corr_s1 = {5'd15, 5'd3};
      default: act_corr_s1 = 10'd0;
    endcase
  endfunction

  always_comb begin
    logic signed [7:0]  lut_in;
    logic [7:0]         mag;
    logic [9:0]         corr;
    logic signed [7:0]  pos_v, delta;
    logic [5:0]         neg_x;
    logic [6:0]         abs_x;
    logic [2:0]         seg_e, seg_r;
    logic signed [15:0] frac_e, frac_r, base_e, del_e, base_r, del_r;
    logic signed [31:0] raw_val;
    logic               half_bit, low_zero, quot_lsb_even, is_exact_tie;

    neg_x  = 6'd0;
    seg_e  = 3'd0;
    frac_e = 16'sd0;
    base_e = 16'sd0;
    del_e  = 16'sd0;
    lut_in = is_lut_op_i ? in_a_i : 8'sd0;

    // Nonlinear SiLU / GELU
    mag   = lut_in[7] ? -$unsigned(lut_in) : $unsigned(lut_in);
    corr  = act_corr_s1(mag);
    delta = $signed({3'b0, (vxm_op_i == groq_pkg::VXM_GELU) ? corr[4:0] : corr[9:5]});
    pos_v = lut_in[7] ? 8'sd0 : lut_in;
    nl_o  = pos_v - delta;

    // EXP LUT (strictly positive in [1, 127] -> 7-bit unsigned magnitude)
    if (lut_in >= 8'sd0) begin
      exp_o = 7'd127;
    end else if (lut_in <= -8'sd64) begin
      exp_o = 7'd1;
    end else begin
      neg_x  = -lut_in[5:0];
      seg_e  = neg_x[5:3];
      frac_e = $signed({13'd0, neg_x[2:0]});
      case (seg_e)
        3'd0: begin base_e = 16'sd127; del_e = (frac_e <<< 2); end
        3'd1: begin base_e = 16'sd95;  del_e = (frac_e <<< 1) + frac_e; end
        3'd2: begin base_e = 16'sd71;  del_e = (frac_e <<< 1); end
        3'd3: begin base_e = 16'sd55;  del_e = (frac_e <<< 1); end
        3'd4: begin base_e = 16'sd39;  del_e = frac_e; end
        3'd5: begin base_e = 16'sd31;  del_e = frac_e; end
        3'd6: begin base_e = 16'sd23;  del_e = frac_e; end
        default: begin base_e = 16'sd15; del_e = frac_e; end
      endcase
      exp_o  = 7'(base_e - del_e);
    end

    // RSQRT LUT (strictly positive in [25, 127] -> 7-bit unsigned magnitude)
    abs_x  = (lut_in < 8'sd0) ? ((lut_in == -8'sd128) ? 7'd127 : -lut_in[6:0]) : lut_in[6:0];
    seg_r  = abs_x[6:4];
    frac_r = $signed({12'd0, abs_x[3:0]});
    case (seg_r)
      3'd0: begin base_r = 16'sd127; del_r = (frac_r <<< 1) + frac_r; end
      3'd1: begin base_r = 16'sd79;  del_r = (frac_r <<< 1); end
      3'd2: begin base_r = 16'sd55;  del_r = frac_r; end
      3'd3: begin base_r = 16'sd43;  del_r = frac_r; end
      3'd4: begin base_r = 16'sd35;  del_r = 16'sd0; end
      3'd5: begin base_r = 16'sd31;  del_r = 16'sd0; end
      3'd6: begin base_r = 16'sd28;  del_r = 16'sd0; end
      default: begin base_r = 16'sd25; del_r = 16'sd0; end
    endcase
    rsqrt_o  = 7'(base_r - (del_r >>> 1));

    // Quantizer shift & RNE tie pre-computation (exact 32-bit signed base)
    raw_val = use_accum_32b_i ? in_acc32_i : {{24{in_a_i[7]}}, in_a_i};
    case (quant_shift_i)
      3'd0: begin q_base_o = raw_val;                               half_bit = 1'b0;       low_zero = 1'b1;                  quot_lsb_even = ~raw_val[0]; end
      3'd1: begin q_base_o = {raw_val[31], raw_val[31:1]};          half_bit = raw_val[0]; low_zero = 1'b1;                  quot_lsb_even = ~raw_val[1]; end
      3'd2: begin q_base_o = {{2{raw_val[31]}}, raw_val[31:2]};     half_bit = raw_val[1]; low_zero = (raw_val[0] == 1'b0);  quot_lsb_even = ~raw_val[2]; end
      3'd3: begin q_base_o = {{3{raw_val[31]}}, raw_val[31:3]};     half_bit = raw_val[2]; low_zero = (raw_val[1:0] == 2'd0); quot_lsb_even = ~raw_val[3]; end
      3'd4: begin q_base_o = {{4{raw_val[31]}}, raw_val[31:4]};     half_bit = raw_val[3]; low_zero = (raw_val[2:0] == 3'd0); quot_lsb_even = ~raw_val[4]; end
      3'd5: begin q_base_o = {{5{raw_val[31]}}, raw_val[31:5]};     half_bit = raw_val[4]; low_zero = (raw_val[3:0] == 4'd0); quot_lsb_even = ~raw_val[5]; end
      3'd6: begin q_base_o = {{6{raw_val[31]}}, raw_val[31:6]};     half_bit = raw_val[5]; low_zero = (raw_val[4:0] == 5'd0); quot_lsb_even = ~raw_val[6]; end
      default: begin q_base_o = {{7{raw_val[31]}}, raw_val[31:7]};  half_bit = raw_val[6]; low_zero = (raw_val[5:0] == 6'd0); quot_lsb_even = ~raw_val[7]; end
    endcase
    is_exact_tie = half_bit && low_zero;
    q_inc_o      = half_bit && !((prec_mode_i == groq_pkg::PREC_INT8_RNE) && is_exact_tie && quot_lsb_even);
    acc_byte_o   = $signed(in_acc32_i[8*quant_shift_i[1:0] +: 8]);
  end
endmodule : groq_vxm_lane_s1

module groq_vxm_lane_s2 (
  input  logic               op_valid_i,
  input  logic               is_mul_op_i,
  input  logic [3:0]         vxm_op_i,
  input  logic [3:0]         prec_mode_i,
  input  logic               use_accum_32b_i,
  input  logic signed [7:0]  in_a_i,
  input  logic signed [7:0]  in_b_i,
  input  logic signed [7:0]  in_c_i,
  input  logic signed [31:0] in_acc32_i,
  input  logic signed [7:0]  nl_i,
  input  logic [6:0]         exp_i,
  input  logic [6:0]         rsqrt_i,
  input  logic signed [31:0] q_base_i,
  input  logic               q_inc_i,
  input  logic signed [7:0]  acc_byte_i,
  input  logic signed [15:0] tree_sum_scalar_i,
  input  logic signed [7:0]  tree_max_scalar_i,
  output logic signed [7:0]  out_lane_o,
  output logic signed [31:0] out_acc32_o
);

  function automatic logic signed [7:0] sat_int8_s2(input logic signed [31:0] val);
    if (val > 32'sd127) sat_int8_s2 = 8'sd127;
    else if (val < -32'sd128) sat_int8_s2 = -8'sd128;
    else sat_int8_s2 = $signed(val[7:0]);
  endfunction

  logic signed [7:0]  mul_a, mul_b;
  logic signed [15:0] mul_prod;

  assign mul_a = is_mul_op_i ? ((vxm_op_i == groq_pkg::VXM_SWIGLU) ? nl_i : in_a_i) : 8'sd0;
  assign mul_b = is_mul_op_i ? in_b_i : 8'sd0;

  groq_vxm_mul8s u_s2_mul (
    .a (mul_a),
    .b (mul_b),
    .p (mul_prod)
  );

  logic signed [32:0] q_rounded;
  logic signed [7:0]  q_int8, q_final;
  always_comb begin
    q_rounded = {q_base_i[31], q_base_i} + (q_inc_i ? 33'sd1 : 33'sd0);
    if (q_rounded > 33'sd127)       q_int8 = 8'sd127;
    else if (q_rounded < -33'sd128) q_int8 = -8'sd128;
    else                            q_int8 = $signed(q_rounded[7:0]);
    if (prec_mode_i == groq_pkg::PREC_FP8_E4M3) begin
      if (q_int8 == 8'sd127)     q_final = 8'sd126;
      else if (q_int8 == -8'sd1) q_final = -8'sd2;
      else                       q_final = q_int8;
    end else begin
      q_final = q_int8;
    end
  end

  always_comb begin
    out_lane_o  = 8'sd0;
    out_acc32_o = 32'sd0;
    if (op_valid_i) begin
      unique case (vxm_op_i)
        groq_pkg::VXM_NOP: begin
          out_lane_o  = 8'sd0;
          out_acc32_o = in_acc32_i;
        end
        groq_pkg::VXM_ADD: begin
          out_acc32_o = {{24{in_a_i[7]}}, in_a_i} + {{24{in_b_i[7]}}, in_b_i};
          out_lane_o  = sat_int8_s2(out_acc32_o);
        end
        groq_pkg::VXM_SUB: begin
          out_acc32_o = {{24{in_a_i[7]}}, in_a_i} - {{24{in_b_i[7]}}, in_b_i};
          out_lane_o  = sat_int8_s2(out_acc32_o);
        end
        groq_pkg::VXM_MUL: begin
          out_acc32_o = {{16{mul_prod[15]}}, mul_prod};
          out_lane_o  = sat_int8_s2(out_acc32_o);
        end
        groq_pkg::VXM_FMA: begin
          out_acc32_o = {{16{mul_prod[15]}}, mul_prod} +
                        (use_accum_32b_i ? in_acc32_i : {{24{in_c_i[7]}}, in_c_i});
          out_lane_o  = sat_int8_s2(out_acc32_o);
        end
        groq_pkg::VXM_MAX_ELEM: begin
          out_lane_o  = (in_a_i >= in_b_i) ? in_a_i : in_b_i;
          out_acc32_o = {{24{out_lane_o[7]}}, out_lane_o};
        end
        groq_pkg::VXM_MIN_ELEM: begin
          out_lane_o  = (in_a_i <= in_b_i) ? in_a_i : in_b_i;
          out_acc32_o = {{24{out_lane_o[7]}}, out_lane_o};
        end
        groq_pkg::VXM_RELU: begin
          out_lane_o  = (in_a_i <= 8'sd0) ? 8'sd0 : in_a_i;
          out_acc32_o = {{24{out_lane_o[7]}}, out_lane_o};
        end
        groq_pkg::VXM_SILU, groq_pkg::VXM_GELU: begin
          out_lane_o  = nl_i;
          out_acc32_o = {{24{nl_i[7]}}, nl_i};
        end
        groq_pkg::VXM_SWIGLU: begin
          out_acc32_o = $signed({{16{mul_prod[15]}}, mul_prod}) >>> 6;
          out_lane_o  = sat_int8_s2(out_acc32_o);
        end
        groq_pkg::VXM_EXP_LUT: begin
          out_lane_o  = $signed({1'b0, exp_i});
          out_acc32_o = {25'd0, exp_i};
        end
        groq_pkg::VXM_RSQRT_LUT: begin
          out_lane_o  = $signed({1'b0, rsqrt_i});
          out_acc32_o = {25'd0, rsqrt_i};
        end
        groq_pkg::VXM_REDUCE_SUM: begin
          out_acc32_o = {{16{tree_sum_scalar_i[15]}}, tree_sum_scalar_i};
          out_lane_o  = sat_int8_s2(out_acc32_o);
        end
        groq_pkg::VXM_REDUCE_MAX: begin
          out_lane_o  = tree_max_scalar_i;
          out_acc32_o = {{24{tree_max_scalar_i[7]}}, tree_max_scalar_i};
        end
        groq_pkg::VXM_QUANT_SCALE: begin
          out_acc32_o = use_accum_32b_i ? in_acc32_i : {{24{in_a_i[7]}}, in_a_i};
          if (use_accum_32b_i && prec_mode_i == groq_pkg::PREC_ACC_BYTE)
            out_lane_o = acc_byte_i;
          else
            out_lane_o = q_final;
        end
        default: begin
          out_lane_o  = 8'sd0;
          out_acc32_o = 32'sd0;
        end
      endcase
    end
  end
endmodule : groq_vxm_lane_s2

module groq_vxm_mul8s (
  input  logic signed [7:0]  a,
  input  logic signed [7:0]  b,
  output logic signed [15:0] p
);
  assign p = a * b;
endmodule : groq_vxm_mul8s

module groq_vxm_reduce16 (
  input  logic [127:0]        stream_a_i,
  output logic signed [15:0]  sum_o,
  output logic signed [7:0]   max_o
);
  logic signed [7:0]  in_a   [0:15];
  logic signed [15:0] sum_l1 [0:7];
  logic signed [15:0] sum_l2 [0:3];
  logic signed [15:0] sum_l3 [0:1];
  logic signed [7:0]  max_l1 [0:7];
  logic signed [7:0]  max_l2 [0:3];
  logic signed [7:0]  max_l3 [0:1];

  always_comb begin
    for (int i = 0; i < 16; i++) in_a[i] = $signed(stream_a_i[i*8 +: 8]);
    for (int k = 0; k < 8; k++) begin
      sum_l1[k] = {{8{in_a[2*k][7]}}, in_a[2*k]} + {{8{in_a[2*k + 1][7]}}, in_a[2*k + 1]};
      max_l1[k] = (in_a[2*k] >= in_a[2*k + 1]) ? in_a[2*k] : in_a[2*k + 1];
    end
    for (int k = 0; k < 4; k++) begin
      sum_l2[k] = sum_l1[2*k] + sum_l1[2*k + 1];
      max_l2[k] = (max_l1[2*k] >= max_l1[2*k + 1]) ? max_l1[2*k] : max_l1[2*k + 1];
    end
    for (int k = 0; k < 2; k++) begin
      sum_l3[k] = sum_l2[2*k] + sum_l2[2*k + 1];
      max_l3[k] = (max_l2[2*k] >= max_l2[2*k + 1]) ? max_l2[2*k] : max_l2[2*k + 1];
    end
    sum_o = sum_l3[0] + sum_l3[1];
    max_o = (max_l3[0] >= max_l3[1]) ? max_l3[0] : max_l3[1];
  end
endmodule : groq_vxm_reduce16
/* verilator lint_on DECLFILENAME */

`endif // GROQ_VXM_SLICE_SV
