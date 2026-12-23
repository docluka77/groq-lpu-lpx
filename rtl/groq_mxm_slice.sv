// =============================================================================
// File: rtl/groq_mxm_slice.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Matrix Execution Module (MXM) Slice ? Systolic / Wavefront
//              Tensor Contraction Engine (West SLICE_MXM_W & East SLICE_MXM_E)
//              Features:
//              - Dual Ping-Pong Weight Staging Buffers (weight_buf_bank0/1)
//                with zero-cycle active bank swap (groq_pkg::MXM_SWAP_WEIGHT) and
//                concurrent background weight pre-loading.
//              - Multi-Precision Tensor Modes: groq_pkg::PREC_INT8, groq_pkg::PREC_FP8_E4M3,
//                groq_pkg::PREC_FP16 / groq_pkg::PREC_BF16 planar contraction into 32-bit accum.
//              - Zero-Skip / Operand Isolation Gating (act_zero_gate_en_i):
//                Multi-precision isolation and exact INT8 zero telemetry.
//              - Fixed 2-cycle deterministic pipeline latency.
// =============================================================================
`ifndef GROQ_MXM_SLICE_SV
`define GROQ_MXM_SLICE_SV

`include "groq_pkg.sv"

module groq_mxm_slice #(
  parameter int P_LANES        = groq_pkg::SUPERLANE_LANES,
  parameter int P_ELEM_BITS    = groq_pkg::ELEM_BITS,
  parameter int P_STREAM_WIDTH = groq_pkg::STREAM_WIDTH,
  parameter int P_ACCUM_BITS   = 32,
  parameter int P_LATENCY      = 2,
  parameter bit P_ENABLE_FP8   = 1'b1,
  parameter bit P_ENABLE_FP16  = 1'b1
) (
  input  logic                                clk,
  input  logic                                rst_n,

  // VLIW Control & Precision Mode
  input  logic [3:0]                          mxm_op_i,
  input  logic [3:0]                          prec_mode_i,
  input  logic [3:0]                          weight_row_idx_i,
  input  logic                                act_zero_gate_en_i,
  input  logic                                accum_clear_i,
  input  logic                                accum_preload_en_i,

  // Concurrent Background Weight Staging Port (Zero-Stall Preload)
  input  logic                                bg_wt_load_en_i,
  input  logic [3:0]                          bg_wt_row_idx_i,
  input  logic [P_STREAM_WIDTH-1:0]           bg_wt_data_i,

  // Spatial Stream Inputs (Activations & Weight Stream)
  input  logic                                stream_act_valid_i,
  input  logic [P_STREAM_WIDTH-1:0]           stream_act_data_i,
  input  logic                                stream_wt_valid_i,
  input  logic [P_STREAM_WIDTH-1:0]           stream_wt_data_i,
  input  logic [P_LANES*P_ACCUM_BITS-1:0]     accum_preload_data_i,

  // Status, Zero-Skip Telemetry & Deterministic Stream Outputs
  output logic                                active_bank_o,
  output logic [P_LANES-1:0]                  zero_skip_gate_mask_o,
  output logic [4:0]                          zero_skip_count_o,
  output logic                                out_valid_o,
  output logic [P_STREAM_WIDTH-1:0]           stream_out_data_o,
  output logic [P_LANES*P_ACCUM_BITS-1:0]     accum_vec_o
);

  // ---------------------------------------------------------------------------
  // 1. Dual Ping-Pong Weight Staging Buffers (16 rows x 16 cols x 8-bit)
  // ---------------------------------------------------------------------------
  logic [P_LANES-1:0][P_ELEM_BITS-1:0] weight_buf_bank0 [0:P_LANES-1];
  logic [P_LANES-1:0][P_ELEM_BITS-1:0] weight_buf_bank1 [0:P_LANES-1];
  logic                                active_bank_q;

  assign active_bank_o = active_bank_q;

  // Select incoming weight vector from dedicated weight stream or act stream
  logic [P_STREAM_WIDTH-1:0] wt_load_vec;
  assign wt_load_vec = stream_wt_valid_i ? stream_wt_data_i : stream_act_data_i;

  // Background bank write decode: never modifies active_bank_q during execution
  logic load_bank0_en;
  logic load_bank1_en;
  logic [3:0] bank0_wr_row;
  logic [3:0] bank1_wr_row;
  logic [P_STREAM_WIDTH-1:0] bank0_wr_data;
  logic [P_STREAM_WIDTH-1:0] bank1_wr_data;

  always_comb begin
    load_bank0_en = 1'b0;
    load_bank1_en = 1'b0;
    bank0_wr_row  = weight_row_idx_i;
    bank1_wr_row  = weight_row_idx_i;
    bank0_wr_data = wt_load_vec;
    bank1_wr_data = wt_load_vec;

    if (mxm_op_i == groq_pkg::MXM_LOAD_WEIGHT_B0) begin
      load_bank0_en = 1'b1;
    end else if (mxm_op_i == groq_pkg::MXM_LOAD_WEIGHT_B1) begin
      load_bank1_en = 1'b1;
    end

    // Concurrent background preload always targets inactive bank (!active_bank_q)
    if (bg_wt_load_en_i) begin
      if (active_bank_q == 1'b1) begin
        load_bank0_en = 1'b1;
        bank0_wr_row  = bg_wt_row_idx_i;
        bank0_wr_data = bg_wt_data_i;
      end else begin
        load_bank1_en = 1'b1;
        bank1_wr_row  = bg_wt_row_idx_i;
        bank1_wr_data = bg_wt_data_i;
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      active_bank_q <= 1'b0;
      for (int r = 0; r < P_LANES; r++) begin
        weight_buf_bank0[r] <= '0;
        weight_buf_bank1[r] <= '0;
      end
    end else begin
      if (mxm_op_i == groq_pkg::MXM_SWAP_WEIGHT) begin
        active_bank_q <= ~active_bank_q;
      end
      if (load_bank0_en) begin
        for (int c = 0; c < P_LANES; c++) begin
          weight_buf_bank0[bank0_wr_row][c] <= bank0_wr_data[c*P_ELEM_BITS +: P_ELEM_BITS];
        end
      end
      if (load_bank1_en) begin
        for (int c = 0; c < P_LANES; c++) begin
          weight_buf_bank1[bank1_wr_row][c] <= bank1_wr_data[c*P_ELEM_BITS +: P_ELEM_BITS];
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // 2. Zero-Skip / Operand Isolation Gating & Active Weight Bank Selection
  // ---------------------------------------------------------------------------
  localparam bit INT8_PRODUCT_REG = (P_LANES == 16) && !P_ENABLE_FP8 && !P_ENABLE_FP16;
  logic [P_LANES-1:0][P_ELEM_BITS-1:0] act_lane_raw;
  logic [P_LANES-1:0]                  lane_is_zero;
  logic [P_LANES-1:0][P_ELEM_BITS-1:0] iso_act_lane;
  logic [P_LANES-1:0][P_ELEM_BITS-1:0] iso_wt_mat [0:P_LANES-1];

  always_comb begin
    zero_skip_count_o = 5'd0;
    for (int r = 0; r < P_LANES; r++) begin
      act_lane_raw[r] = stream_act_data_i[r*P_ELEM_BITS +: P_ELEM_BITS];
    end
    for (int r = 0; r < P_LANES; r++) begin
      if (P_ENABLE_FP16 && ((prec_mode_i == groq_pkg::PREC_FP16) || (prec_mode_i == groq_pkg::PREC_BF16))) begin
        // 16-bit planar pair (2*k+1, 2*k): only zero-gate when both bytes of the 16b operand are zero
        lane_is_zero[r] = (act_lane_raw[2*(r/2)] == 8'h00) && (act_lane_raw[2*(r/2)+1] == 8'h00);
      end else begin
        // Detect zero in INT8 (8'h00) or FP8 (+0.0 / -0.0 where bits[6:0]==0)
        lane_is_zero[r] = (act_lane_raw[r] == 8'h00) ||
                          (P_ENABLE_FP8 &&
                           ((prec_mode_i == groq_pkg::PREC_FP8_E4M3) || (prec_mode_i == groq_pkg::PREC_FP8_E5M2)) &&
                           (act_lane_raw[r][6:0] == 7'h00));
      end
      zero_skip_gate_mask_o[r] = act_zero_gate_en_i & lane_is_zero[r];
      if (zero_skip_gate_mask_o[r]) begin
        zero_skip_count_o = zero_skip_count_o + 5'd1;
      end
      // In INT8-only columns, the zero byte is already exactly zero.
      // Keep the zero counter but do not drive 128 weight bits per row
      // from the zero detector. Preserve FP signed-zero isolation.
      if (!INT8_PRODUCT_REG && zero_skip_gate_mask_o[r]) begin
        iso_act_lane[r]   = 8'h00;
        for (int c = 0; c < P_LANES; c++) begin
          iso_wt_mat[r][c] = 8'h00;
        end
      end else begin
        iso_act_lane[r] = act_lane_raw[r];
        for (int c = 0; c < P_LANES; c++) begin
          iso_wt_mat[r][c] = active_bank_q ? weight_buf_bank1[r][c] : weight_buf_bank0[r][c];
        end
      end
    end
  end

  // ---------------------------------------------------------------------------
  // 3. Shared Multi-Precision PE Core (Single 8x8 Mul Shared by INT8 & FP8)
  //    + Compact Constant-Shift FP8 Scaler (22-bit exact, zero 32b barrel shl)
  // ---------------------------------------------------------------------------
  localparam int DELTA_W = (P_ENABLE_FP8 || P_ENABLE_FP16) ? 27 : 20;

  function automatic logic [21:0] fp8_scale22(
    input logic [7:0] man_prod,
    input logic [4:0] exp_sum
  );
    begin
      case (exp_sum)
        5'd3:    fp8_scale22 = {21'd0, man_prod[7]};
        5'd4:    fp8_scale22 = {20'd0, man_prod[7:6]};
        5'd5:    fp8_scale22 = {19'd0, man_prod[7:5]};
        5'd6:    fp8_scale22 = {18'd0, man_prod[7:4]};
        5'd7:    fp8_scale22 = {17'd0, man_prod[7:3]};
        5'd8:    fp8_scale22 = {16'd0, man_prod[7:2]};
        5'd9:    fp8_scale22 = {15'd0, man_prod[7:1]};
        5'd10:   fp8_scale22 = {14'd0, man_prod};
        5'd11:   fp8_scale22 = {13'd0, man_prod, 1'd0};
        5'd12:   fp8_scale22 = {12'd0, man_prod, 2'd0};
        5'd13:   fp8_scale22 = {11'd0, man_prod, 3'd0};
        5'd14:   fp8_scale22 = {10'd0, man_prod, 4'd0};
        5'd15:   fp8_scale22 = {9'd0,  man_prod, 5'd0};
        5'd16:   fp8_scale22 = {8'd0,  man_prod, 6'd0};
        5'd17:   fp8_scale22 = {7'd0,  man_prod, 7'd0};
        5'd18:   fp8_scale22 = {6'd0,  man_prod, 8'd0};
        5'd19:   fp8_scale22 = {5'd0,  man_prod, 9'd0};
        5'd20:   fp8_scale22 = {4'd0,  man_prod, 10'd0};
        5'd21:   fp8_scale22 = {3'd0,  man_prod, 11'd0};
        5'd22:   fp8_scale22 = {2'd0,  man_prod, 12'd0};
        5'd23:   fp8_scale22 = {1'd0,  man_prod, 13'd0};
        5'd24:   fp8_scale22 = {       man_prod, 14'd0};
        5'd25:   fp8_scale22 = {man_prod[6:0], 15'd0};
        5'd26:   fp8_scale22 = {man_prod[5:0], 16'd0};
        5'd27:   fp8_scale22 = {man_prod[4:0], 17'd0};
        5'd28:   fp8_scale22 = {man_prod[3:0], 18'd0};
        5'd29:   fp8_scale22 = {man_prod[2:0], 19'd0};
        5'd30:   fp8_scale22 = {man_prod[1:0], 20'd0};
        default: fp8_scale22 = 22'd0;
      endcase
    end
  endfunction

  // ---------------------------------------------------------------------------
  // 4. 16x16 Wavefront Contraction Array with Shared 4-Level Balanced Tree
  //    (Hierarchical groq_mxm_mul8s -> groq_mxm_col_int8 preserves bottom-up
  //     Formality boundary; flattened automatically in Yosys/OpenROAD)
  // ---------------------------------------------------------------------------
  logic                            mode_is_fp8;
  logic                            mode_is_fp16;
  logic signed [DELTA_W-1:0]       mac_delta_narrow [0:P_LANES-1];
  logic signed [P_ACCUM_BITS-1:0]  mac_delta_comb   [0:P_LANES-1];

  assign mode_is_fp8  = P_ENABLE_FP8  && ((prec_mode_i == groq_pkg::PREC_FP8_E4M3) || (prec_mode_i == groq_pkg::PREC_FP8_E5M2));
  assign mode_is_fp16 = P_ENABLE_FP16 && ((prec_mode_i == groq_pkg::PREC_FP16)     || (prec_mode_i == groq_pkg::PREC_BF16));

  if (INT8_PRODUCT_REG) begin : gen_int8_cols
    logic [127:0] act_col_vec;
    always_comb begin
      for (int r = 0; r < 16; r++) act_col_vec[r*8 +: 8] = iso_act_lane[r];
    end
    for (genvar gc = 0; gc < 16; gc++) begin : gen_col
      logic [127:0] wt_col_vec;
      always_comb begin
        for (int r = 0; r < 16; r++) wt_col_vec[r*8 +: 8] = iso_wt_mat[r][gc];
      end
      groq_mxm_col_int8 u_col (
        .clk     (clk),
        .act_i   (act_col_vec),
        .wt_i    (wt_col_vec),
        .delta_o (mac_delta_narrow[gc])
      );
      assign mac_delta_comb[gc] = {{(P_ACCUM_BITS-DELTA_W){mac_delta_narrow[gc][DELTA_W-1]}}, mac_delta_narrow[gc]};
    end
    logic _unused_delta_xor;
    always_comb begin
      _unused_delta_xor = mode_is_fp8 ^ mode_is_fp16;
      for (int gc_u = 0; gc_u < 16; gc_u++) _unused_delta_xor ^= ^mac_delta_comb[gc_u];
    end
    wire _unused_int8_cols = &{1'b0, _unused_delta_xor};
  end else begin : gen_multiprec_array
    logic signed [7:0]         pe_mul_a  [0:P_LANES-1][0:P_LANES-1];
    logic signed [7:0]         pe_mul_b  [0:P_LANES-1][0:P_LANES-1];
    logic signed [15:0]        pe_prod16 [0:P_LANES-1][0:P_LANES-1];
    logic signed [DELTA_W-1:0] pe_term   [0:P_LANES-1][0:P_LANES-1];

    always_comb begin
      for (int c = 0; c < P_LANES; c++) begin
        for (int r = 0; r < P_LANES; r++) begin
          logic [3:0] fp8_exp_a, fp8_exp_w, fp8_man_a, fp8_man_w;
          fp8_exp_a = iso_act_lane[r][6:3];
          fp8_exp_w = iso_wt_mat[r][c][6:3];
          fp8_man_a = (fp8_exp_a == 4'd0) ? {1'b0, iso_act_lane[r][2:0]} : {1'b1, iso_act_lane[r][2:0]};
          fp8_man_w = (fp8_exp_w == 4'd0) ? {1'b0, iso_wt_mat[r][c][2:0]} : {1'b1, iso_wt_mat[r][c][2:0]};
          pe_mul_a[c][r] = (P_ENABLE_FP8 && mode_is_fp8) ? $signed({4'd0, fp8_man_a}) : $signed(iso_act_lane[r]);
          pe_mul_b[c][r] = (P_ENABLE_FP8 && mode_is_fp8) ? $signed({4'd0, fp8_man_w}) : $signed(iso_wt_mat[r][c]);
        end
      end
    end

    for (genvar gc = 0; gc < P_LANES; gc++) begin : gen_pe_col
      for (genvar gr = 0; gr < P_LANES; gr++) begin : gen_pe_row
        groq_mxm_mul8s u_pe_mul (
          .a (pe_mul_a[gc][gr]),
          .b (pe_mul_b[gc][gr]),
          .p (pe_prod16[gc][gr])
        );
      end
    end

    always_comb begin
      for (int c = 0; c < P_LANES; c++) begin
        for (int r = 0; r < P_LANES; r++) begin
          if (P_ENABLE_FP8 && mode_is_fp8) begin
            logic [4:0]                fp8_exp_sum;
            logic [21:0]               fp8_sc;
            logic signed [DELTA_W-1:0] fp8_signed;
            fp8_exp_sum = {1'b0, iso_act_lane[r][6:3]} + {1'b0, iso_wt_mat[r][c][6:3]};
            fp8_sc      = fp8_scale22(pe_prod16[c][r][7:0], fp8_exp_sum);
            fp8_signed  = DELTA_W'(fp8_sc);
            pe_term[c][r] = (iso_act_lane[r][7] ^ iso_wt_mat[r][c][7]) ? -fp8_signed : fp8_signed;
          end else begin
            pe_term[c][r] = {{(DELTA_W-16){pe_prod16[c][r][15]}}, pe_prod16[c][r]};
          end
        end
        if (P_LANES == 16) begin
          logic signed [DELTA_W-1:0] l1 [0:7];
          logic signed [DELTA_W-1:0] l2 [0:3];
          logic signed [DELTA_W-1:0] l3 [0:1];
          for (int k = 0; k < 8; k++) begin
            if (P_ENABLE_FP16 && mode_is_fp16) begin
              logic signed [31:0] p16;
              p16 = $signed({iso_act_lane[2*k+1], iso_act_lane[2*k]}) *
                    $signed({iso_wt_mat[2*k+1][c], iso_wt_mat[2*k][c]});
              l1[k] = DELTA_W'(p16 >>> 8);
            end else begin
              l1[k] = pe_term[c][2*k] + pe_term[c][2*k+1];
            end
          end
          for (int k = 0; k < 4; k++) l2[k] = l1[2*k] + l1[2*k+1];
          for (int k = 0; k < 2; k++) l3[k] = l2[2*k] + l2[2*k+1];
          mac_delta_narrow[c] = l3[0] + l3[1];
        end else begin
          mac_delta_narrow[c] = '0;
          if (P_ENABLE_FP16 && mode_is_fp16) begin
            for (int k = 0; k < (P_LANES / 2); k++) begin
              logic signed [31:0] p16;
              p16 = $signed({iso_act_lane[2*k+1], iso_act_lane[2*k]}) *
                    $signed({iso_wt_mat[2*k+1][c], iso_wt_mat[2*k][c]});
              mac_delta_narrow[c] = mac_delta_narrow[c] + DELTA_W'(p16 >>> 8);
            end
          end else begin
            for (int r = 0; r < P_LANES; r++) begin
              mac_delta_narrow[c] = mac_delta_narrow[c] + pe_term[c][r];
            end
          end
        end
        mac_delta_comb[c] = {{(P_ACCUM_BITS-DELTA_W){mac_delta_narrow[c][DELTA_W-1]}}, mac_delta_narrow[c]};
      end
    end
  end

  // ---------------------------------------------------------------------------
  // 5. Deterministic 2-Stage Pipeline (Stage 1: Product Reg, Stage 2: Accum)
  // ---------------------------------------------------------------------------
  logic                           exec_en;
  logic                           clear_cmd;
  logic                           preload_cmd;
  logic                           exec_en_s1;
  logic                           clear_s1;
  logic                           preload_s1;
  logic signed [DELTA_W-1:0]      mac_delta_s1   [0:P_LANES-1];
  logic signed [P_ACCUM_BITS-1:0] preload_vec_s1 [0:P_LANES-1];
  logic signed [P_ACCUM_BITS-1:0] accum_q        [0:P_LANES-1];
  logic                           out_valid_q;

  assign exec_en     = (mxm_op_i == groq_pkg::MXM_SYSTOLIC_EXEC) && stream_act_valid_i;
  assign clear_cmd   = accum_clear_i || (mxm_op_i == groq_pkg::MXM_ACCUM_CLEAR);
  assign preload_cmd = accum_preload_en_i || (mxm_op_i == groq_pkg::MXM_ACCUM_PRELOAD);

  // Preserve the two existing architectural edges. INT8 captures all
  // signed products at issue. The other formats capture the reduced delta.
  if (INT8_PRODUCT_REG) begin : gen_product_stage
    for (genvar c = 0; c < P_LANES; c++) begin : gen_delta
      assign mac_delta_s1[c] = mac_delta_narrow[c];
    end
  end else begin : gen_delta_stage
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        for (int c = 0; c < P_LANES; c++) mac_delta_s1[c] <= '0;
      end else begin
        for (int c = 0; c < P_LANES; c++)
          mac_delta_s1[c] <= exec_en ? mac_delta_narrow[c] : '0;
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      exec_en_s1  <= 1'b0;
      clear_s1    <= 1'b0;
      preload_s1  <= 1'b0;
      out_valid_q <= 1'b0;
      for (int c = 0; c < P_LANES; c++) begin
        preload_vec_s1[c] <= 32'sd0;
        accum_q[c]        <= 32'sd0;
      end
    end else begin
      // Pipeline Stage 1
      exec_en_s1 <= exec_en;
      clear_s1   <= clear_cmd;
      preload_s1 <= preload_cmd;
      for (int c = 0; c < P_LANES; c++) begin
        preload_vec_s1[c] <= $signed(accum_preload_data_i[c*P_ACCUM_BITS +: P_ACCUM_BITS]);
      end

      // Pipeline Stage 2 (Deterministic Latency = 2 cycles from exec_en)
      out_valid_q <= exec_en_s1;
      for (int c = 0; c < P_LANES; c++) begin
        if (clear_s1) begin
          accum_q[c] <= 32'sd0;
        end else if (preload_s1) begin
          accum_q[c] <= preload_vec_s1[c];
        end else if (exec_en_s1) begin
          accum_q[c] <= accum_q[c] + {{(P_ACCUM_BITS-DELTA_W){mac_delta_s1[c][DELTA_W-1]}}, mac_delta_s1[c]};
        end
      end
    end
  end

  assign out_valid_o = (P_LATENCY > 0) ? out_valid_q : exec_en;

  always_comb begin
    for (int c = 0; c < P_LANES; c++) begin
      accum_vec_o[c*P_ACCUM_BITS +: P_ACCUM_BITS]   = accum_q[c];
      stream_out_data_o[c*P_ELEM_BITS +: P_ELEM_BITS] = accum_q[c][P_ELEM_BITS-1:0];
    end
  end

  // ---------------------------------------------------------------------------
  // 6. Formal Verification Assertions (Yosys SAT & Verilator Clean)
  // ---------------------------------------------------------------------------
`ifdef FORMAL
  /* verilator lint_off SYNCASYNCNET */
  logic [P_STREAM_WIDTH-1:0]           f_act_d1;
  logic [3:0]                          f_prec_d1;
  logic [1:0]                          f_past_valid;
  logic                                f_exec_d1, f_exec_d2;
  logic                                f_active_bank_d1;
  logic [3:0]                          f_op_d1;
  logic [P_LANES-1:0][P_ELEM_BITS-1:0] f_wt_b0_r0_d1;
  logic [P_LANES-1:0][P_ELEM_BITS-1:0] f_wt_b1_r0_d1;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      f_act_d1         <= '0;
      f_prec_d1        <= '0;
      f_past_valid     <= 2'b00;
      f_exec_d1        <= 1'b0;
      f_exec_d2        <= 1'b0;
      f_active_bank_d1 <= 1'b0;
      f_op_d1          <= 4'd0;
      f_wt_b0_r0_d1    <= '0;
      f_wt_b1_r0_d1    <= '0;
    end else begin
      f_past_valid     <= {f_past_valid[0], 1'b1};
      f_act_d1         <= stream_act_data_i;
      f_prec_d1        <= prec_mode_i;
      f_exec_d1        <= exec_en;
      f_exec_d2        <= f_exec_d1;
      f_active_bank_d1 <= active_bank_q;
      f_op_d1          <= mxm_op_i;
      f_wt_b0_r0_d1    <= weight_buf_bank0[0];
      f_wt_b1_r0_d1    <= weight_buf_bank1[0];
    end
  end

  always_ff @(posedge clk) begin
    if (rst_n) begin
      // Properties 1 and 2 sample the same operands as the delta under test.
      if (!INT8_PRODUCT_REG || f_past_valid[0]) begin
        if ((INT8_PRODUCT_REG ? f_act_d1 : stream_act_data_i) == '0) begin
          for (int c = 0; c < P_LANES; c++) assert (mac_delta_comb[c] == 32'sd0);
        end
        if (((INT8_PRODUCT_REG ? f_prec_d1 : prec_mode_i) == groq_pkg::PREC_INT8) &&
            ((INT8_PRODUCT_REG ? f_act_d1 : stream_act_data_i) == {{(P_STREAM_WIDTH-8){1'b0}}, 8'h01})) begin
          for (int c = 0; c < P_LANES; c++) begin
            if (INT8_PRODUCT_REG) begin
              if (f_active_bank_d1) begin assert (mac_delta_comb[c] == $signed(f_wt_b1_r0_d1[c])); end
              else assert (mac_delta_comb[c] == $signed(f_wt_b0_r0_d1[c]));
            end else begin
              if (active_bank_q) begin assert (mac_delta_comb[c] == $signed(weight_buf_bank1[0][c])); end
              else assert (mac_delta_comb[c] == $signed(weight_buf_bank0[0][c]));
            end
          end
        end
      end

      // Property 3: Zero-Skip Operand Isolation preserves exact activation value
      for (int r = 0; r < P_LANES; r++) begin
        if (zero_skip_gate_mask_o[r]) begin
          assert (iso_act_lane[r] == 8'h00);
        end else begin
          assert (iso_act_lane[r] == act_lane_raw[r]);
        end
      end

      // Property 4: Ping-Pong Weight Buffer Isolation & Zero-Cycle Swap
      if (f_past_valid[0]) begin
        if ((f_active_bank_d1 == 1'b0) && (f_op_d1 != groq_pkg::MXM_LOAD_WEIGHT_B0)) begin
          assert (weight_buf_bank0[0] == f_wt_b0_r0_d1);
        end
        if ((f_active_bank_d1 == 1'b1) && (f_op_d1 != groq_pkg::MXM_LOAD_WEIGHT_B1)) begin
          assert (weight_buf_bank1[0] == f_wt_b1_r0_d1);
        end
        if (f_op_d1 == groq_pkg::MXM_SWAP_WEIGHT) begin
          assert (active_bank_o == ~f_active_bank_d1);
        end
      end

      // Property 5: Deterministic 2-cycle pipeline valid propagation
      if (f_past_valid[1]) begin
        assert (out_valid_o == f_exec_d2);
      end
    end
  end
  /* verilator lint_on SYNCASYNCNET */
`endif

endmodule : groq_mxm_slice

/* verilator lint_off DECLFILENAME */
module groq_mxm_mul8s (
  input  logic signed [7:0]  a,
  input  logic signed [7:0]  b,
  output logic signed [15:0] p
);
  assign p = a * b;
endmodule : groq_mxm_mul8s

module groq_mxm_col_int8 (
  input  logic               clk,
  input  logic [127:0]       act_i,
  input  logic [127:0]       wt_i,
  output logic signed [19:0] delta_o
);
  logic signed [15:0] prod16 [0:15];
  logic signed [15:0] product_q [0:15];
  logic signed [19:0] term   [0:15];
  logic signed [19:0] l1     [0:7];
  logic signed [19:0] l2     [0:3];
  logic signed [19:0] l3     [0:1];

  for (genvar gr = 0; gr < 16; gr++) begin : gen_pe_row
    groq_mxm_mul8s u_pe_mul (
      .a ($signed(act_i[gr*8 +: 8])),
      .b ($signed(wt_i[gr*8 +: 8])),
      .p (prod16[gr])
    );
    // Unconditional product capture breaks the wide issue-enable path.
    // Only exec_en_s1 can commit the result. Reset flushes that valid bit.
    always_ff @(posedge clk) product_q[gr] <= prod16[gr];
    assign term[gr] = {{4{product_q[gr][15]}}, product_q[gr]};
  end

  always_comb begin
    for (int k = 0; k < 8; k++) l1[k] = term[2*k] + term[2*k+1];
    for (int k = 0; k < 4; k++) l2[k] = l1[2*k]   + l1[2*k+1];
    for (int k = 0; k < 2; k++) l3[k] = l2[2*k]   + l2[2*k+1];
    delta_o = l3[0] + l3[1];
  end
endmodule : groq_mxm_col_int8
/* verilator lint_on DECLFILENAME */

`endif // GROQ_MXM_SLICE_SV
