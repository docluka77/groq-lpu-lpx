// =============================================================================
// File: rtl/groq_c2c_kv_quant_rx_engine.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Stage 23 NVLink-C2C Prefill-to-Decode KV-Cache Disaggregation
//              Receiver & On-the-Fly BF16/FP16 -> MXFP8/NVFP4 Microscaling
//              Block Quantizer IP:
//              - 16-Lane 16-bit Floating-Point Ingress (BF16 / FP16)
//              - Tree-Based 16-Lane Block Maximum Exponent (E_max) Extractor
//              - Shared E8M0 Block Scale Generator (scale_e8m0_o)
//              - 4 Deterministic Quantization Modes:
//                  2'd0: QUANT_BF16_TO_MXFP8_E4M3 (2x compression)
//                  2'd1: QUANT_FP16_TO_MXFP8_E4M3 (2x compression)
//                  2'd2: QUANT_BF16_TO_NVFP4_E2M1 (4x compression)
//                  2'd3: QUANT_BYPASS_RAW128      (1x raw bypass)
//              - Single-Cycle Registered Pipeline with SRAM Write Forwarding
// =============================================================================
`ifndef GROQ_C2C_KV_QUANT_RX_ENGINE_SV
`define GROQ_C2C_KV_QUANT_RX_ENGINE_SV

module groq_c2c_kv_quant_rx_engine #(
  parameter int P_NUM_LANES  = 16,
  parameter int P_BANK_W     = 2,
  parameter int P_ADDR_W     = 16,
  parameter bit P_PIPE_STAGE = 1'b0  // 0: 1-cycle legacy; 1: 2-cycle high-Fmax (>400 MHz 45nm)
) (
  input  logic                clk,
  input  logic                rst_n,

  // NVLink-C2C KV-Cache Disaggregation Ingress Stream
  input  logic                valid_i,
  input  logic [1:0]          quant_mode_i,
  input  logic [127:0]        kv_in_lo_i,         // Lanes 0..7  (8x 16-bit BF16/FP16)
  input  logic [127:0]        kv_in_hi_i,         // Lanes 8..15 (8x 16-bit BF16/FP16)
  input  logic [P_BANK_W-1:0] target_sram_bank_i,
  input  logic [P_ADDR_W-1:0] target_sram_addr_i,

  // Quantized Microscaling Block & SRAM Write Egress (1-Cycle Registered)
  output logic                valid_o,
  output logic [127:0]        quant_vec_o,
  output logic [7:0]          scale_e8m0_o,
  output logic                sram_wr_en_o,
  output logic [P_BANK_W-1:0] sram_wr_bank_o,
  output logic [P_ADDR_W-1:0] sram_wr_addr_o,

  // Telemetry & Hardware Compression Status
  output logic [4:0]          zero_lanes_cnt_o,
  output logic                nan_inf_clamped_o,
  output logic [1:0]          compression_ratio_code_o,
  // Backward-compatible 7-bit linear-mantissa MXINT8 2x KV mode (default 0 preserves legacy MXFP8)
  input  logic                mxint8_en_i `ifndef SYNTHESIS `ifndef VERILATOR = 1'b0 `endif `endif,
  // Backward-compatible Hardware Outlier Auto-Promotion (NVFP4 -> MXINT8 when block e_max >= thresh)
  input  logic                outlier_auto_promote_en_i `ifndef SYNTHESIS `ifndef VERILATOR = 1'b0 `endif `endif,
  input  logic [7:0]          outlier_exp_thresh_i `ifndef SYNTHESIS `ifndef VERILATOR = 8'd133 `endif `endif, // Default |x| >= 64.0 (2^6)
  output logic                auto_promoted_mxint8_o
);

  // Quantization Mode Encodings
  localparam logic [1:0] QUANT_BF16_TO_MXFP8_E4M3 = 2'd0;
  localparam logic [1:0] QUANT_FP16_TO_MXFP8_E4M3 = 2'd1;
  localparam logic [1:0] QUANT_BF16_TO_NVFP4_E2M1 = 2'd2;
  localparam logic [1:0] QUANT_BYPASS_RAW128      = 2'd3;

  // Compression Ratio Telemetry Codes
  localparam logic [1:0] COMP_RATIO_1X_BYPASS = 2'd1;
  localparam logic [1:0] COMP_RATIO_2X_MXFP8  = 2'd2;
  localparam logic [1:0] COMP_RATIO_4X_NVFP4  = 2'd3;

  // ---------------------------------------------------------------------------
  // Step 1: Per-Lane Field Extraction & FP16 -> Effective E8M7 Normalization
  // ---------------------------------------------------------------------------
  logic [255:0] kv_in_full_c;
  assign kv_in_full_c = {kv_in_hi_i, kv_in_lo_i};

  logic [15:0] raw16_c        [0:P_NUM_LANES-1];
  logic        sign_c         [0:P_NUM_LANES-1];
  logic [7:0]  exp8_c         [0:P_NUM_LANES-1];
  logic [6:0]  frac7_c        [0:P_NUM_LANES-1];
  logic [15:0] is_zero_c;
  logic [15:0] is_nan_inf_c;
  logic [15:0] is_finite_nz_c;
  logic [7:0]  finite_exp8_c  [0:P_NUM_LANES-1];

  always_comb begin
    for (int i = 0; i < P_NUM_LANES; i++) begin
      raw16_c[i] = kv_in_full_c[i*16 +: 16];
      sign_c[i]  = raw16_c[i][15];

      if (quant_mode_i == QUANT_FP16_TO_MXFP8_E4M3) begin
        // FP16: [15]=sign, [14:10]=exp5 (bias 15), [9:0]=mant10
        if (raw16_c[i][14:10] == 5'd0) begin
          exp8_c[i] = 8'd0;
        end else if (raw16_c[i][14:10] == 5'd31) begin
          exp8_c[i] = 8'd255;
        end else begin
          exp8_c[i] = {3'd0, raw16_c[i][14:10]} + 8'd112;
        end
        frac7_c[i] = raw16_c[i][9:3];
      end else begin
        // BF16: [15]=sign, [14:7]=exp8 (bias 127), [6:0]=mant7
        exp8_c[i]  = raw16_c[i][14:7];
        frac7_c[i] = raw16_c[i][6:0];
      end

      is_zero_c[i]      = (exp8_c[i] == 8'd0);
      is_nan_inf_c[i]   = (exp8_c[i] == 8'd255);
      is_finite_nz_c[i] = (exp8_c[i] != 8'd0) && (exp8_c[i] != 8'd255);
      finite_exp8_c[i]  = is_finite_nz_c[i] ? exp8_c[i] : 8'd0;
    end
  end

  // ---------------------------------------------------------------------------
  // Step 2: 4-Stage Balanced Binary Reduction Tree for Block E_max & Scale
  // ---------------------------------------------------------------------------
  logic [7:0] max_lvl1 [0:7];
  logic [7:0] max_lvl2 [0:3];
  logic [7:0] max_lvl3 [0:1];
  logic [7:0] max_tree_exp8_c;
  logic [7:0] e_max_c;
  logic [7:0] scale_e8m0_c;
  logic       auto_promote_c;
  logic [2:0] max_emax_frac3_c;
  logic [3:0] nvfp4_e4m3_exp4_c;
  logic [7:0] scale_nvfp4_e4m3_c;
  /* verilator lint_off UNUSEDSIGNAL */
  logic [7:0] scale_nvfp4_e4m3_q;
  /* verilator lint_on UNUSEDSIGNAL */

  always_comb begin
    for (int i = 0; i < 8; i++) begin
      max_lvl1[i] = (finite_exp8_c[2*i] >= finite_exp8_c[2*i+1]) ?
                     finite_exp8_c[2*i] : finite_exp8_c[2*i+1];
    end
    for (int i = 0; i < 4; i++) begin
      max_lvl2[i] = (max_lvl1[2*i] >= max_lvl1[2*i+1]) ?
                     max_lvl1[2*i] : max_lvl1[2*i+1];
    end
    for (int i = 0; i < 2; i++) begin
      max_lvl3[i] = (max_lvl2[2*i] >= max_lvl2[2*i+1]) ?
                     max_lvl2[2*i] : max_lvl2[2*i+1];
    end
    max_tree_exp8_c = (max_lvl3[0] >= max_lvl3[1]) ? max_lvl3[0] : max_lvl3[1];

    // Default E_max is 8'd127 when all lanes have zero or NaN/Inf exponents
    e_max_c = (|is_finite_nz_c) ? max_tree_exp8_c : 8'd127;

    // Hardware Outlier Auto-Promotion: in 4x NVFP4 mode, promote rare outlier blocks
    // (e.g., Qwen2.5/Llama-3 Key-bias or BOS sink blocks with e_max >= thresh) to 2x MXINT8.
    auto_promote_c = (quant_mode_i == QUANT_BF16_TO_NVFP4_E2M1) &&
                     outlier_auto_promote_en_i &&
                     (|is_finite_nz_c) &&
                     (e_max_c >= outlier_exp_thresh_i);

    case (quant_mode_i)
      QUANT_BF16_TO_MXFP8_E4M3,
      QUANT_FP16_TO_MXFP8_E4M3: begin
        if (mxint8_en_i) begin
          // MXINT8 (2x compression, 7-bit linear mantissa + sign):
          // Shared E8M0 scale = e_max + 1 -> step = 2^(e_max-127)/64 (eliminates Key-outlier Softmax noise!)
          scale_e8m0_c = (e_max_c < 8'd254) ? (e_max_c + 8'd1) : 8'd254;
        end else begin
          // Use full 14 normal E4M3 exponent bins (rel_exp in 1..14 => 2^14 = 16,384x dynamic range)
          // to preserve non-outlier channels alongside strong LLM Key-cache outliers (Qwen2.5 / Llama-3).
          scale_e8m0_c = (e_max_c > 8'd14) ? (e_max_c - 8'd14) : 8'd0;
        end
      end
      QUANT_BF16_TO_NVFP4_E2M1: begin
        if (auto_promote_c) begin
          scale_e8m0_c = (e_max_c < 8'd254) ? (e_max_c + 8'd1) : 8'd254;
        end else begin
          scale_e8m0_c = (e_max_c > 8'd3) ? (e_max_c - 8'd3) : 8'd0;
        end
      end
      default: begin // QUANT_BYPASS_RAW128
        scale_e8m0_c = 8'd127;
      end
    endcase

    // BUG-LIT-006: Native NVIDIA NVFP4 FP8 E4M3 Fractional Block Scale (S35/S79)
    max_emax_frac3_c = 3'd0;
    for (int i = 0; i < P_NUM_LANES; i++) begin
      if (is_finite_nz_c[i] && (exp8_c[i] == e_max_c)) begin
        if (frac7_c[i][6:4] > max_emax_frac3_c) begin
          max_emax_frac3_c = frac7_c[i][6:4];
        end
      end
    end
    if (scale_e8m0_c <= 8'd120) begin
      nvfp4_e4m3_exp4_c = 4'd1;
    end else if (scale_e8m0_c >= 8'd134) begin
      nvfp4_e4m3_exp4_c = 4'd14;
    end else begin
      nvfp4_e4m3_exp4_c = scale_e8m0_c[3:0] - 4'd8;
    end
    scale_nvfp4_e4m3_c = (|is_finite_nz_c) ? {1'b0, nvfp4_e4m3_exp4_c, max_emax_frac3_c} : 8'd0;
  end

  // ---------------------------------------------------------------------------
  // Step 2.5: Optional High-Fmax Pipeline Stage Between E_max Tree & Quantizers
  // ---------------------------------------------------------------------------
  logic                s1_valid;
  logic [1:0]          s1_quant_mode;
  logic                s1_mxint8_en;
  logic [P_BANK_W-1:0] s1_bank;
  logic [P_ADDR_W-1:0] s1_addr;
  logic [127:0]        s1_kv_in_lo;
  logic                s1_sign        [0:P_NUM_LANES-1];
  logic [7:0]          s1_exp8        [0:P_NUM_LANES-1];
  logic [6:0]          s1_frac7       [0:P_NUM_LANES-1];
  logic [15:0]         s1_is_zero;
  logic [15:0]         s1_is_nan_inf;
  logic [7:0]          s1_e_max;
  logic [7:0]          s1_scale_e8m0;
  logic [7:0]          s1_scale_nvfp4_e4m3;
  logic                s1_auto_promote;

  generate
    if (P_PIPE_STAGE) begin : gen_pipe_s1
      always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
          s1_valid            <= 1'b0;
          s1_quant_mode       <= 2'd0;
          s1_mxint8_en        <= 1'b0;
          s1_bank             <= '0;
          s1_addr             <= '0;
          s1_kv_in_lo         <= 128'd0;
          s1_is_zero          <= 16'd0;
          s1_is_nan_inf       <= 16'd0;
          s1_e_max            <= 8'd127;
          s1_scale_e8m0       <= 8'd127;
          s1_scale_nvfp4_e4m3 <= 8'd0;
          s1_auto_promote     <= 1'b0;
          for (int i = 0; i < P_NUM_LANES; i++) begin
            s1_sign[i]  <= 1'b0;
            s1_exp8[i]  <= 8'd0;
            s1_frac7[i] <= 7'd0;
          end
        end else begin
          s1_valid            <= valid_i;
          s1_quant_mode       <= quant_mode_i;
          s1_mxint8_en        <= mxint8_en_i;
          s1_bank             <= target_sram_bank_i;
          s1_addr             <= target_sram_addr_i;
          s1_kv_in_lo         <= kv_in_lo_i;
          s1_is_zero          <= is_zero_c;
          s1_is_nan_inf       <= is_nan_inf_c;
          s1_e_max            <= e_max_c;
          s1_scale_e8m0       <= scale_e8m0_c;
          s1_scale_nvfp4_e4m3 <= scale_nvfp4_e4m3_c;
          s1_auto_promote     <= auto_promote_c;
          for (int i = 0; i < P_NUM_LANES; i++) begin
            s1_sign[i]  <= sign_c[i];
            s1_exp8[i]  <= exp8_c[i];
            s1_frac7[i] <= frac7_c[i];
          end
        end
      end
    end else begin : gen_comb_s1
      always_comb begin
        s1_valid            = valid_i;
        s1_quant_mode       = quant_mode_i;
        s1_mxint8_en        = mxint8_en_i;
        s1_bank             = target_sram_bank_i;
        s1_addr             = target_sram_addr_i;
        s1_kv_in_lo         = kv_in_lo_i;
        s1_is_zero          = is_zero_c;
        s1_is_nan_inf       = is_nan_inf_c;
        s1_e_max            = e_max_c;
        s1_scale_e8m0       = scale_e8m0_c;
        s1_scale_nvfp4_e4m3 = scale_nvfp4_e4m3_c;
        s1_auto_promote     = auto_promote_c;
        for (int i = 0; i < P_NUM_LANES; i++) begin
          s1_sign[i]  = sign_c[i];
          s1_exp8[i]  = exp8_c[i];
          s1_frac7[i] = frac7_c[i];
        end
      end
    end
  endgenerate

  // ---------------------------------------------------------------------------
  // Step 3: Per-Lane Microscaling Quantization (MXFP8 E4M3, MXINT8 & NVFP4 E2M1)
  // ---------------------------------------------------------------------------
  logic [7:0]   rel_exp_c        [0:P_NUM_LANES-1];
  logic [7:0]   mxfp8_lane_c     [0:P_NUM_LANES-1];
  logic [7:0]   mxint8_lane_c    [0:P_NUM_LANES-1];
  logic [3:0]   nvfp4_lane_c     [0:P_NUM_LANES-1];
  logic [127:0] mxfp8_pack128_c;
  logic [127:0] mxint8_pack128_c;
  logic [63:0]  nvfp4_pack64_c;
  logic [127:0] quant_vec_c;
  logic [4:0]   zero_lanes_cnt_c;
  logic         nan_inf_clamped_c;
  logic [1:0]   comp_ratio_c;

  always_comb begin
    zero_lanes_cnt_c = 5'd0;
    for (int i = 0; i < P_NUM_LANES; i++) begin
      zero_lanes_cnt_c = zero_lanes_cnt_c + {4'd0, s1_is_zero[i]};
      rel_exp_c[i]     = s1_exp8[i] - s1_scale_e8m0;

      // MXFP8_E4M3 Quantization with 1-bit round-to-nearest (frac7[3]):
      // [7]=sign, [6:3]=exp4 (1..14), [2:0]=mant3 — full 14-exponent dynamic range
      if (s1_is_zero[i]) begin
        mxfp8_lane_c[i] = {s1_sign[i], 7'd0};
      end else if (s1_is_nan_inf[i]) begin
        mxfp8_lane_c[i] = {s1_sign[i], 4'd14, 3'd7};
      end else if (s1_exp8[i] <= s1_scale_e8m0) begin
        mxfp8_lane_c[i] = {s1_sign[i], 7'd0};
      end else begin
        logic [3:0] m8_rnd;
        logic [7:0] e8_rnd;
        m8_rnd = {1'b0, s1_frac7[i][6:4]} + {3'd0, s1_frac7[i][3]};
        e8_rnd = rel_exp_c[i] + {7'd0, m8_rnd[3]};
        if (e8_rnd > 8'd14) begin
          mxfp8_lane_c[i] = {s1_sign[i], 4'd14, 3'd7};
        end else begin
          mxfp8_lane_c[i] = {s1_sign[i], e8_rnd[3:0], m8_rnd[2:0]};
        end
      end

      // NVFP4_E2M1 Quantization with 1-bit round-to-nearest (eliminates systematic truncation bias):
      // [3]=sign, [2:1]=exp2 (0=subnormal 0.5, 1..3=normal), [0]=mant1
      if (s1_is_zero[i]) begin
        nvfp4_lane_c[i] = {s1_sign[i], 3'd0};
      end else if (s1_is_nan_inf[i]) begin
        nvfp4_lane_c[i] = {s1_sign[i], 2'd3, 1'b1};
      end else if (s1_exp8[i] < s1_scale_e8m0) begin
        // Values in [0.5, 1.0) * 2^(scale-127) round to nearest subnormal 1.0 (3'b001) instead of flushing to 0
        nvfp4_lane_c[i] = (({1'b0, s1_exp8[i]} + 9'd1) == {1'b0, s1_scale_e8m0}) ? {s1_sign[i], 3'b001} : {s1_sign[i], 3'd0};
      end else if (s1_exp8[i] == s1_scale_e8m0) begin
        nvfp4_lane_c[i] = {s1_sign[i], (s1_frac7[i][6] ? 3'b010 : 3'b001)};
      end else begin
        logic [1:0] m4_rnd;
        logic [7:0] e4_rnd;
        m4_rnd = {1'b0, s1_frac7[i][6]} + {1'b0, s1_frac7[i][5]};
        e4_rnd = rel_exp_c[i] + {7'd0, m4_rnd[1]};
        if (e4_rnd >= 8'd4) begin
          nvfp4_lane_c[i] = {s1_sign[i], 2'd3, 1'b1};
        end else begin
          nvfp4_lane_c[i] = {s1_sign[i], e4_rnd[1:0], m4_rnd[0]};
        end
      end

      // MXINT8 (7-bit linear mantissa + sign, zero multipliers — pure barrel right shift + round-to-nearest)
      if (s1_is_zero[i]) begin
        mxint8_lane_c[i] = 8'd0;
      end else if (s1_is_nan_inf[i]) begin
        mxint8_lane_c[i] = s1_sign[i] ? 8'h81 : 8'h7F; // -127 / +127
      end else begin
        logic [7:0] sh_diff;
        logic [8:0] mant9;
        logic [7:0] mag8;
        logic [6:0] mag7;
        sh_diff = (s1_e_max >= s1_exp8[i]) ? (s1_e_max - s1_exp8[i]) : 8'd0;
        mant9   = {1'b0, 1'b1, s1_frac7[i]};
        unique case (sh_diff)
          8'd0: mag8 = 8'((mant9 + 9'd1)   >> 1);
          8'd1: mag8 = 8'((mant9 + 9'd2)   >> 2);
          8'd2: mag8 = 8'((mant9 + 9'd4)   >> 3);
          8'd3: mag8 = 8'((mant9 + 9'd8)   >> 4);
          8'd4: mag8 = 8'((mant9 + 9'd16)  >> 5);
          8'd5: mag8 = 8'((mant9 + 9'd32)  >> 6);
          8'd6: mag8 = 8'((mant9 + 9'd64)  >> 7);
          8'd7: mag8 = 8'((mant9 + 9'd128) >> 8);
          default: mag8 = 8'd0;
        endcase
        mag7 = (mag8 >= 8'd127) ? 7'd127 : mag8[6:0];
        mxint8_lane_c[i] = s1_sign[i] ? (-{1'b0, mag7}) : {1'b0, mag7};
      end

      mxfp8_pack128_c[i*8 +: 8]  = mxfp8_lane_c[i];
      mxint8_pack128_c[i*8 +: 8] = mxint8_lane_c[i];
      nvfp4_pack64_c[i*4 +: 4]   = nvfp4_lane_c[i];
    end

    case (s1_quant_mode)
      QUANT_BF16_TO_MXFP8_E4M3,
      QUANT_FP16_TO_MXFP8_E4M3: begin
        quant_vec_c       = s1_mxint8_en ? mxint8_pack128_c : mxfp8_pack128_c;
        nan_inf_clamped_c = |s1_is_nan_inf;
        comp_ratio_c      = COMP_RATIO_2X_MXFP8;
      end
      QUANT_BF16_TO_NVFP4_E2M1: begin
        quant_vec_c       = s1_auto_promote ? mxint8_pack128_c : {nvfp4_pack64_c, nvfp4_pack64_c};
        nan_inf_clamped_c = |s1_is_nan_inf;
        comp_ratio_c      = s1_auto_promote ? COMP_RATIO_2X_MXFP8 : COMP_RATIO_4X_NVFP4;
      end
      QUANT_BYPASS_RAW128: begin
        quant_vec_c       = s1_kv_in_lo;
        nan_inf_clamped_c = 1'b0;
        comp_ratio_c      = COMP_RATIO_1X_BYPASS;
      end
      default: begin
        quant_vec_c       = s1_kv_in_lo;
        nan_inf_clamped_c = 1'b0;
        comp_ratio_c      = COMP_RATIO_1X_BYPASS;
      end
    endcase
  end

  // ---------------------------------------------------------------------------
  // Step 4: Registered Output Stage & SRAM Write Forwarding
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      valid_o                  <= 1'b0;
      quant_vec_o              <= 128'd0;
      scale_e8m0_o             <= 8'd0;
      sram_wr_en_o             <= 1'b0;
      sram_wr_bank_o           <= '0;
      sram_wr_addr_o           <= '0;
      zero_lanes_cnt_o         <= 5'd0;
      nan_inf_clamped_o        <= 1'b0;
      compression_ratio_code_o <= COMP_RATIO_1X_BYPASS;
      scale_nvfp4_e4m3_q       <= 8'd0;
      auto_promoted_mxint8_o   <= 1'b0;
    end else begin
      valid_o                  <= s1_valid;
      quant_vec_o              <= quant_vec_c;
      scale_e8m0_o             <= s1_scale_e8m0;
      sram_wr_en_o             <= s1_valid;
      sram_wr_bank_o           <= s1_bank;
      sram_wr_addr_o           <= s1_addr;
      zero_lanes_cnt_o         <= zero_lanes_cnt_c;
      nan_inf_clamped_o        <= nan_inf_clamped_c;
      compression_ratio_code_o <= comp_ratio_c;
      scale_nvfp4_e4m3_q       <= s1_scale_nvfp4_e4m3;
      auto_promoted_mxint8_o   <= s1_valid && s1_auto_promote;
    end
  end

`ifdef FORMAL
  // Past-valid & delayed input tracking for registered pipeline proofs
  logic        f_past_valid;
  logic [1:0]  f_past_mode;
  logic        f_past_mxint8;
  logic        f_past_autoprom;
  logic [15:0] f_past_sign;
  logic [15:0] f_past_is_zero;
  logic [15:0] f_past_is_emax;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      f_past_valid    <= 1'b0;
      f_past_mode     <= 2'd0;
      f_past_mxint8   <= 1'b0;
      f_past_autoprom <= 1'b0;
      f_past_sign     <= 16'd0;
      f_past_is_zero  <= 16'd0;
      f_past_is_emax  <= 16'd0;
    end else begin
      f_past_valid    <= 1'b1;
      f_past_mode     <= quant_mode_i;
      f_past_mxint8   <= mxint8_en_i;
      f_past_autoprom <= auto_promote_c;
      for (int k = 0; k < P_NUM_LANES; k++) begin
        f_past_sign[k]    <= sign_c[k];
        f_past_is_zero[k] <= is_zero_c[k];
        f_past_is_emax[k] <= is_finite_nz_c[k] && (exp8_c[k] == e_max_c);
      end
    end
  end

  // Combinational & Registered Formal Invariants
  always_comb begin
    // Invariant 4a: Combinational zero-lane popcount bound
    assert (zero_lanes_cnt_c <= 5'd16);

    for (int k = 0; k < P_NUM_LANES; k++) begin
      // Invariant 1: Zero-input preservation in MXFP8_E4M3, MXINT8 & NVFP4_E2M1
      if (is_zero_c[k]) begin
        assert (mxfp8_lane_c[k][6:0] == 7'd0);
        assert (mxint8_lane_c[k]     == 8'd0);
        assert (nvfp4_lane_c[k][2:0] == 3'd0);
      end
      // Invariant 2: Sign-bit preservation across all quantized lanes (MXINT8 stays strictly signed [-127,+127])
      assert (mxfp8_lane_c[k][7] == sign_c[k]);
      assert (nvfp4_lane_c[k][3] == sign_c[k]);
      assert (mxint8_lane_c[k] != 8'h80);
      if (sign_c[k]) assert ($signed(mxint8_lane_c[k]) <= 8'sd0);
      else           assert ($signed(mxint8_lane_c[k]) >= 8'sd0);

      // Invariant 3: Maximum finite lane (exp8 == E_max) never overflows or underflows to zero
      if (is_finite_nz_c[k] && (exp8_c[k] == e_max_c)) begin
        if (quant_mode_i == QUANT_BF16_TO_MXFP8_E4M3 || quant_mode_i == QUANT_FP16_TO_MXFP8_E4M3) begin
          if (mxint8_en_i) begin
            if (sign_c[k]) assert ($signed(mxint8_lane_c[k]) <= -8'sd64 && $signed(mxint8_lane_c[k]) >= -8'sd127);
            else           assert ($signed(mxint8_lane_c[k]) >= 8'sd64  && $signed(mxint8_lane_c[k]) <= 8'sd127);
          end else begin
            assert (mxfp8_lane_c[k][6:3] >= 4'd1 && mxfp8_lane_c[k][6:3] <= 4'd14);
          end
        end
        if (quant_mode_i == QUANT_BF16_TO_NVFP4_E2M1 && !auto_promote_c) begin
          assert (nvfp4_lane_c[k][2:1] >= 2'd1 && nvfp4_lane_c[k][2:1] <= 2'd3);
        end
        if (quant_mode_i == QUANT_BF16_TO_NVFP4_E2M1 && auto_promote_c) begin
          if (sign_c[k]) assert ($signed(mxint8_lane_c[k]) <= -8'sd64 && $signed(mxint8_lane_c[k]) >= -8'sd127);
          else           assert ($signed(mxint8_lane_c[k]) >= 8'sd64  && $signed(mxint8_lane_c[k]) <= 8'sd127);
        end
      end
    end
    if (rst_n) begin
      // Invariant 4b: Registered zero_lanes_cnt_o <= 16 and sram_wr_en_o == valid_o
      assert (zero_lanes_cnt_o <= 5'd16);
      assert (sram_wr_en_o == valid_o);
      // Invariant 5 (BUG-LIT-006): Native NVFP4 FP8 E4M3 scale non-negativity & zero-block preservation
      assert (scale_nvfp4_e4m3_q[7] == 1'b0);

      if (f_past_valid) begin
        if (&f_past_is_zero) begin
          assert (scale_nvfp4_e4m3_q == 8'd0);
        end
        for (int k = 0; k < P_NUM_LANES; k++) begin
          if (f_past_mode == QUANT_BF16_TO_MXFP8_E4M3 || f_past_mode == QUANT_FP16_TO_MXFP8_E4M3) begin
            if (f_past_mxint8) begin
              if (f_past_is_zero[k]) assert (quant_vec_o[k*8 +: 8] == 8'd0);
              if (f_past_is_emax[k]) assert (quant_vec_o[k*8 +: 8] != 8'd0 && quant_vec_o[k*8 +: 8] != 8'h80);
            end else begin
              assert (quant_vec_o[k*8 + 7] == f_past_sign[k]);
              if (f_past_is_zero[k]) assert (quant_vec_o[k*8 +: 7] == 7'd0);
              if (f_past_is_emax[k]) assert (quant_vec_o[k*8 + 3 +: 4] >= 4'd1 && quant_vec_o[k*8 + 3 +: 4] <= 4'd14);
            end
          end else if (f_past_mode == QUANT_BF16_TO_NVFP4_E2M1) begin
            if (f_past_autoprom) begin
              if (f_past_is_zero[k]) assert (quant_vec_o[k*8 +: 8] == 8'd0);
              if (f_past_is_emax[k]) assert (quant_vec_o[k*8 +: 8] != 8'd0 && quant_vec_o[k*8 +: 8] != 8'h80);
            end else begin
              assert (quant_vec_o[k*4 + 3] == f_past_sign[k]);
              if (f_past_is_zero[k]) assert (quant_vec_o[k*4 +: 3] == 3'd0);
              if (f_past_is_emax[k]) assert (quant_vec_o[k*4 + 1 +: 2] >= 2'd1 && quant_vec_o[k*4 + 1 +: 2] <= 2'd3);
            end
          end
        end
      end
    end
  end
`endif

endmodule

`endif // GROQ_C2C_KV_QUANT_RX_ENGINE_SV
