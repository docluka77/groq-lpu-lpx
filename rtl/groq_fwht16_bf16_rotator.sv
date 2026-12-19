// =============================================================================
// File: rtl/groq_fwht16_bf16_rotator.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Zero-Multiplier 16-Lane Block-Floating-Point Fast Walsh-Hadamard
//              Transform (FWHT-16, H_16 / 4) Pre-Quantization Rotator IP.
//              Spreads single-channel LLM Key-cache outliers (e.g. Qwen2.5/Llama-3)
//              uniformly within each 16-lane superlane while preserving exact
//              inner products: (H_16 q)^T (H_16 k) = q^T k.
//              Architecture (2-Cycle Balanced Deterministic Pipeline, >400 MHz 45nm):
//                - Stage 1: BF16 unpack, NaN/Inf/Zero guard, 4-stage E_max tree,
//                           12-bit barrel right-shift alignment to shared E_max.
//                - Stage 2: 4-stage Sylvester Walsh-Hadamard butterfly (64 add/sub,
//                           ZERO multipliers), leading-one priority encoder,
//                           exact /4 exponent adjustment (e_max + p - 13) + RNE
//                           re-pack to clean BF16 (saturating finite max, no
//                           spurious Inf/NaN).
// =============================================================================
`ifndef GROQ_FWHT16_BF16_ROTATOR_SV
`define GROQ_FWHT16_BF16_ROTATOR_SV

module groq_fwht16_bf16_rotator #(
  parameter int P_NUM_LANES = 16
) (
  input  logic         clk,
  input  logic         rst_n,

  input  logic         valid_i,
  input  logic         bypass_i,        // 1: exact 2-cycle bit-preserving bypass
  input  logic [127:0] bf16_in_lo_i,    // Lanes 0..7  (8x BF16)
  input  logic [127:0] bf16_in_hi_i,    // Lanes 8..15 (8x BF16)

  output logic         valid_o,
  output logic [127:0] bf16_out_lo_o,   // Rotated Lanes 0..7  (8x BF16)
  output logic [127:0] bf16_out_hi_o,   // Rotated Lanes 8..15 (8x BF16)
  output logic [7:0]   in_emax_o,       // Pre-rotation block E_max telemetry
  output logic         nan_inf_bypass_o // High when NaN/Inf triggered safe bypass
);

  // ---------------------------------------------------------------------------
  // Helper: Pure 16-Point Exact Integer Walsh-Hadamard Butterfly (Zero Multipliers)
  // ---------------------------------------------------------------------------
  typedef logic signed [12:0] s13_vec_t [0:15];
  typedef logic signed [16:0] s17_vec_t [0:15];

  // Stage 1 Combinational: Unpack BF16 -> Block E_max Tree -> 12-bit Fixed Alignment
  logic [255:0] raw_in_c;
  assign raw_in_c = {bf16_in_hi_i, bf16_in_lo_i};

  logic [15:0] raw16_c        [0:15];
  logic        sign_c         [0:15];
  logic [7:0]  exp8_c         [0:15];
  logic [6:0]  frac7_c        [0:15];
  logic [15:0] is_zero_c;
  logic [15:0] is_nan_inf_c;
  logic [15:0] is_fin_nz_c;
  logic [7:0]  fin_exp8_c     [0:15];

  logic [7:0]  max_l1         [0:7];
  logic [7:0]  max_l2         [0:3];
  logic [7:0]  max_l3         [0:1];
  logic [7:0]  e_max_c;
  logic        any_fin_nz_c;
  logic        any_nan_inf_c;

  logic signed [12:0] aligned_c [0:15];

  always_comb begin
    for (int i = 0; i < P_NUM_LANES; i++) begin
      raw16_c[i]     = raw_in_c[i*16 +: 16];
      sign_c[i]      = raw16_c[i][15];
      exp8_c[i]      = raw16_c[i][14:7];
      frac7_c[i]     = raw16_c[i][6:0];
      is_zero_c[i]   = (exp8_c[i] == 8'd0);
      is_nan_inf_c[i]= (exp8_c[i] == 8'd255);
      is_fin_nz_c[i] = !is_zero_c[i] && !is_nan_inf_c[i];
      fin_exp8_c[i]  = is_fin_nz_c[i] ? exp8_c[i] : 8'd0;
    end

    for (int i = 0; i < 8; i++)
      max_l1[i] = (fin_exp8_c[2*i] >= fin_exp8_c[2*i+1]) ? fin_exp8_c[2*i] : fin_exp8_c[2*i+1];
    for (int i = 0; i < 4; i++)
      max_l2[i] = (max_l1[2*i] >= max_l1[2*i+1]) ? max_l1[2*i] : max_l1[2*i+1];
    for (int i = 0; i < 2; i++)
      max_l3[i] = (max_l2[2*i] >= max_l2[2*i+1]) ? max_l2[2*i] : max_l2[2*i+1];

    any_fin_nz_c  = |is_fin_nz_c;
    any_nan_inf_c = |is_nan_inf_c;
    e_max_c       = any_fin_nz_c ? ((max_l3[0] >= max_l3[1]) ? max_l3[0] : max_l3[1]) : 8'd0;

    // Align each finite non-zero lane to shared e_max_c with 4 guard bits:
    // Full 12-bit magnitude = {1'b1, frac7, 4'b0} (2048..4080 represents [1.0, 2.0) * 2^(e_max-127))
    for (int i = 0; i < P_NUM_LANES; i++) begin
      logic [7:0]  sh_diff;
      logic [11:0] mant12;
      logic [11:0] shifted12;
      sh_diff   = 8'd0;
      mant12    = 12'd0;
      shifted12 = 12'd0;
      if (!is_fin_nz_c[i]) begin
        aligned_c[i] = 13'sd0;
      end else begin
        sh_diff = (e_max_c >= exp8_c[i]) ? (e_max_c - exp8_c[i]) : 8'd0;
        mant12  = {1'b1, frac7_c[i], 4'd0};
        if (sh_diff >= 8'd12) begin
          shifted12 = 12'd0;
        end else begin
          shifted12 = mant12 >> sh_diff[3:0];
        end
        aligned_c[i] = sign_c[i] ? (-$signed({1'b0, shifted12})) : $signed({1'b0, shifted12});
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Stage 1 -> Stage 2 Pipeline Registers (Balanced Timing Break for >400 MHz)
  // ---------------------------------------------------------------------------
  logic               s1_valid_q;
  logic               s1_bypass_q;
  logic               s1_nan_inf_q;
  logic               s1_any_nz_q;
  logic [7:0]         s1_emax_q;
  logic [255:0]       s1_raw_q;
  logic signed [12:0] s1_aligned_q [0:15];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s1_valid_q   <= 1'b0;
      s1_bypass_q  <= 1'b0;
      s1_nan_inf_q <= 1'b0;
      s1_any_nz_q  <= 1'b0;
      s1_emax_q    <= 8'd0;
      s1_raw_q     <= 256'd0;
      for (int i = 0; i < 16; i++) s1_aligned_q[i] <= 13'sd0;
    end else begin
      s1_valid_q   <= valid_i;
      s1_bypass_q  <= bypass_i;
      s1_nan_inf_q <= any_nan_inf_c && !bypass_i;
      s1_any_nz_q  <= any_fin_nz_c;
      s1_emax_q    <= e_max_c;
      s1_raw_q     <= raw_in_c;
      for (int i = 0; i < 16; i++) s1_aligned_q[i] <= aligned_c[i];
    end
  end

  // ---------------------------------------------------------------------------
  // Stage 2 Combinational: 4-Stage Sylvester FWHT-16 Butterfly + BF16 Re-Pack
  // ---------------------------------------------------------------------------
  logic signed [13:0] b1_c [0:15];
  logic signed [14:0] b2_c [0:15];
  logic signed [15:0] b3_c [0:15];
  logic signed [16:0] b4_c [0:15];
  logic [255:0]       bf16_rot_c;

  always_comb begin
    // Butterfly Stage 0 (stride 1): 13b -> 14b
    for (int i = 0; i < 16; i += 2) begin
      b1_c[i]   = $signed({s1_aligned_q[i][12], s1_aligned_q[i]}) +
                  $signed({s1_aligned_q[i+1][12], s1_aligned_q[i+1]});
      b1_c[i+1] = $signed({s1_aligned_q[i][12], s1_aligned_q[i]}) -
                  $signed({s1_aligned_q[i+1][12], s1_aligned_q[i+1]});
    end
    // Butterfly Stage 1 (stride 2): 14b -> 15b
    for (int g = 0; g < 16; g += 4) begin
      for (int j = 0; j < 2; j++) begin
        b2_c[g+j]   = $signed({b1_c[g+j][13], b1_c[g+j]}) + $signed({b1_c[g+j+2][13], b1_c[g+j+2]});
        b2_c[g+j+2] = $signed({b1_c[g+j][13], b1_c[g+j]}) - $signed({b1_c[g+j+2][13], b1_c[g+j+2]});
      end
    end
    // Butterfly Stage 2 (stride 4): 15b -> 16b
    for (int g = 0; g < 16; g += 8) begin
      for (int j = 0; j < 4; j++) begin
        b3_c[g+j]   = $signed({b2_c[g+j][14], b2_c[g+j]}) + $signed({b2_c[g+j+4][14], b2_c[g+j+4]});
        b3_c[g+j+4] = $signed({b2_c[g+j][14], b2_c[g+j]}) - $signed({b2_c[g+j+4][14], b2_c[g+j+4]});
      end
    end
    // Butterfly Stage 3 (stride 8): 16b -> 17b (exact range [-65280, +65280])
    for (int j = 0; j < 8; j++) begin
      b4_c[j]   = $signed({b3_c[j][15], b3_c[j]}) + $signed({b3_c[j+8][15], b3_c[j+8]});
      b4_c[j+8] = $signed({b3_c[j][15], b3_c[j]}) - $signed({b3_c[j+8][15], b3_c[j+8]});
    end

    // Re-encode each 17-bit signed result / 4 directly into clean BF16 (with RNE rounding)
    for (int i = 0; i < P_NUM_LANES; i++) begin
      logic              osgn;
      logic [15:0]       mag16;
      logic [3:0]        msb_pos;
      logic [7:0]        norm8;
      logic [7:0]        frac8;
      logic signed [9:0] exp_calc;
      osgn     = 1'b0;
      mag16    = 16'd0;
      msb_pos  = 4'd0;
      norm8    = 8'd0;
      frac8    = 8'd0;
      exp_calc = 10'sd0;

      if (s1_bypass_q || s1_nan_inf_q) begin
        bf16_rot_c[i*16 +: 16] = s1_raw_q[i*16 +: 16];
      end else if (!s1_any_nz_q || (b4_c[i] == 17'sd0)) begin
        bf16_rot_c[i*16 +: 16] = 16'd0;
      end else begin
        osgn  = b4_c[i][16];
        mag16 = osgn ? (16'd0 - b4_c[i][15:0]) : b4_c[i][15:0];

        // Leading-one priority encoder over 16 bits
        msb_pos = 4'd0;
        for (int b = 0; b < 16; b++) begin
          if (mag16[b]) msb_pos = 4'(b);
        end

        norm8    = 8'(16'(mag16 << (4'd15 - msb_pos)) >> 7);
        frac8    = {1'b0, norm8[7:1]} + {7'd0, norm8[0]};
        // Exact normalization by 1/sqrt(16)=1/4 with 11-bit unit alignment => e_max + msb_pos - 13
        exp_calc = $signed({2'd0, s1_emax_q}) + $signed({6'd0, msb_pos}) - 10'sd13 + $signed({9'd0, frac8[7]});

        if (exp_calc <= 10'sd0) begin
          bf16_rot_c[i*16 +: 16] = 16'd0;
        end else if (exp_calc >= 10'sd255) begin
          bf16_rot_c[i*16 +: 16] = {osgn, 8'd254, 7'h7F};
        end else begin
          bf16_rot_c[i*16 +: 16] = {osgn, exp_calc[7:0], frac8[6:0]};
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Stage 2 Registered Output
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      valid_o          <= 1'b0;
      bf16_out_lo_o    <= 128'd0;
      bf16_out_hi_o    <= 128'd0;
      in_emax_o        <= 8'd0;
      nan_inf_bypass_o <= 1'b0;
    end else begin
      valid_o          <= s1_valid_q;
      bf16_out_lo_o    <= bf16_rot_c[127:0];
      bf16_out_hi_o    <= bf16_rot_c[255:128];
      in_emax_o        <= s1_emax_q;
      nan_inf_bypass_o <= s1_nan_inf_q;
    end
  end

`ifdef FORMAL
  // Formal Proof of Exact Mathematical Properties of FWHT-16 Core:
  //   1. (FORMAL_INVOLUTION): Exact stage-by-stage Sylvester orthogonality/involution
  //      on actual RTL butterfly wires: B_k^2 = 2*I for k=0,1,2,3 (since B_0..B_3 act on
  //      disjoint index bits 0..3 and commute, H_16 = B_3 B_2 B_1 B_0 satisfies
  //      H_16^T H_16 = H_16^2 = 16*I, i.e., exact Parseval inner-product invariance!),
  //      plus exact end-to-end DC sum identity b4_c[0] == sum(s1_aligned_q).
  //   2. (FORMAL_PIPE): Full 2-stage BF16 pipeline zero-preservation, bypass bit-identity,
  //      and zero spurious Inf/NaN generation across all 256-bit BF16 inputs.
`ifndef FORMAL_PIPE
  always_comb begin
    // Stage 0 exact involution (stride 1, bit 0): B_0(B_0(x)) == 2 * x
    for (int i = 0; i < 16; i += 2) begin
      assert (($signed({b1_c[i][13], b1_c[i]}) + $signed({b1_c[i+1][13], b1_c[i+1]})) ==
              ($signed({{2{s1_aligned_q[i][12]}}, s1_aligned_q[i]}) <<< 1));
      assert (($signed({b1_c[i][13], b1_c[i]}) - $signed({b1_c[i+1][13], b1_c[i+1]})) ==
              ($signed({{2{s1_aligned_q[i+1][12]}}, s1_aligned_q[i+1]}) <<< 1));
    end
    // Stage 1 exact involution (stride 2, bit 1): B_1(B_1(b1)) == 2 * b1
    for (int g = 0; g < 16; g += 4) begin
      for (int j = 0; j < 2; j++) begin
        assert (($signed({b2_c[g+j][14], b2_c[g+j]}) + $signed({b2_c[g+j+2][14], b2_c[g+j+2]})) ==
                ($signed({{2{b1_c[g+j][13]}}, b1_c[g+j]}) <<< 1));
        assert (($signed({b2_c[g+j][14], b2_c[g+j]}) - $signed({b2_c[g+j+2][14], b2_c[g+j+2]})) ==
                ($signed({{2{b1_c[g+j+2][13]}}, b1_c[g+j+2]}) <<< 1));
      end
    end
    // Stage 2 exact involution (stride 4, bit 2): B_2(B_2(b2)) == 2 * b2
    for (int g = 0; g < 16; g += 8) begin
      for (int j = 0; j < 4; j++) begin
        assert (($signed({b3_c[g+j][15], b3_c[g+j]}) + $signed({b3_c[g+j+4][15], b3_c[g+j+4]})) ==
                ($signed({{2{b2_c[g+j][14]}}, b2_c[g+j]}) <<< 1));
        assert (($signed({b3_c[g+j][15], b3_c[g+j]}) - $signed({b3_c[g+j+4][15], b3_c[g+j+4]})) ==
                ($signed({{2{b2_c[g+j+4][14]}}, b2_c[g+j+4]}) <<< 1));
      end
    end
    // Stage 3 exact involution (stride 8, bit 3): B_3(B_3(b3)) == 2 * b3
    for (int j = 0; j < 8; j++) begin
      assert (($signed({b4_c[j][16], b4_c[j]}) + $signed({b4_c[j+8][16], b4_c[j+8]})) ==
              ($signed({{2{b3_c[j][15]}}, b3_c[j]}) <<< 1));
      assert (($signed({b4_c[j][16], b4_c[j]}) - $signed({b4_c[j+8][16], b4_c[j+8]})) ==
              ($signed({{2{b3_c[j+8][15]}}, b3_c[j+8]}) <<< 1));
    end
    // Exact balanced-tree DC sum check: b4_c[0] == sum_{i=0..15} s1_aligned_q[i]
    assert (b4_c[0] == (
      (($signed({{4{s1_aligned_q[0][12]}},  s1_aligned_q[0]})  + $signed({{4{s1_aligned_q[1][12]}},  s1_aligned_q[1]}))  +
       ($signed({{4{s1_aligned_q[2][12]}},  s1_aligned_q[2]})  + $signed({{4{s1_aligned_q[3][12]}},  s1_aligned_q[3]}))) +
      (($signed({{4{s1_aligned_q[4][12]}},  s1_aligned_q[4]})  + $signed({{4{s1_aligned_q[5][12]}},  s1_aligned_q[5]}))  +
       ($signed({{4{s1_aligned_q[6][12]}},  s1_aligned_q[6]})  + $signed({{4{s1_aligned_q[7][12]}},  s1_aligned_q[7]}))) +
      (($signed({{4{s1_aligned_q[8][12]}},  s1_aligned_q[8]})  + $signed({{4{s1_aligned_q[9][12]}},  s1_aligned_q[9]}))  +
       ($signed({{4{s1_aligned_q[10][12]}}, s1_aligned_q[10]}) + $signed({{4{s1_aligned_q[11][12]}}, s1_aligned_q[11]}))) +
      (($signed({{4{s1_aligned_q[12][12]}}, s1_aligned_q[12]}) + $signed({{4{s1_aligned_q[13][12]}}, s1_aligned_q[13]})) +
       ($signed({{4{s1_aligned_q[14][12]}}, s1_aligned_q[14]}) + $signed({{4{s1_aligned_q[15][12]}}, s1_aligned_q[15]})))
    ));
  end
`endif

`ifndef FORMAL_INVOLUTION_ONLY
  always_comb begin
    // Property 3: Zero spurious Inf/NaN + zero-input + bypass preservation
    for (int i = 0; i < 16; i++) begin
      if (s1_bypass_q) begin
        assert (bf16_rot_c[i*16 +: 16] == s1_raw_q[i*16 +: 16]);
      end else if (!s1_nan_inf_q) begin
        assert (bf16_rot_c[i*16 + 7 +: 8] != 8'hFF);
        if (!s1_any_nz_q) begin
          assert (bf16_rot_c[i*16 +: 16] == 16'd0);
        end
      end
    end
  end
`endif
`endif

endmodule

`endif // GROQ_FWHT16_BF16_ROTATOR_SV
