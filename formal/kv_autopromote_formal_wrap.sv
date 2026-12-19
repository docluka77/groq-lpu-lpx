// Formal BMC Wrapper for groq_c2c_kv_quant_rx_engine (all modes + MXINT8 + Outlier Auto-Promote)
`include "groq_c2c_kv_quant_rx_engine.sv"

module kv_autopromote_formal_wrap (
  input  logic         clk,
  input  logic         rst_n,
  input  logic         valid_i,
  input  logic [1:0]   quant_mode_i,
  input  logic [127:0] kv_in_lo_i,
  input  logic [127:0] kv_in_hi_i,
  input  logic [1:0]   target_sram_bank_i,
  input  logic [15:0]  target_sram_addr_i,
  input  logic         mxint8_en_i,
  input  logic         outlier_auto_promote_en_i,
  input  logic [7:0]   outlier_exp_thresh_i,
  output logic         valid_o,
  output logic [127:0] quant_vec_o,
  output logic [7:0]   scale_e8m0_o,
  output logic         sram_wr_en_o,
  output logic [1:0]   sram_wr_bank_o,
  output logic [15:0]  sram_wr_addr_o,
  output logic [4:0]   zero_lanes_cnt_o,
  output logic         nan_inf_clamped_o,
  output logic [1:0]   compression_ratio_code_o,
  output logic         auto_promoted_mxint8_o
);
  logic [1:0] f_cycle = 2'd0;
  always_ff @(posedge clk) begin
    if (f_cycle != 2'd3) f_cycle <= f_cycle + 2'd1;
  end
  always_comb begin
    if (f_cycle == 2'd0) assume (!rst_n);
    else                 assume (rst_n);
  end

  groq_c2c_kv_quant_rx_engine u_dut (
    .clk                       (clk),
    .rst_n                     (rst_n),
    .valid_i                   (valid_i),
    .quant_mode_i              (quant_mode_i),
    .kv_in_lo_i                (kv_in_lo_i),
    .kv_in_hi_i                (kv_in_hi_i),
    .target_sram_bank_i        (target_sram_bank_i),
    .target_sram_addr_i        (target_sram_addr_i),
    .valid_o                   (valid_o),
    .quant_vec_o               (quant_vec_o),
    .scale_e8m0_o              (scale_e8m0_o),
    .sram_wr_en_o              (sram_wr_en_o),
    .sram_wr_bank_o            (sram_wr_bank_o),
    .sram_wr_addr_o            (sram_wr_addr_o),
    .zero_lanes_cnt_o          (zero_lanes_cnt_o),
    .nan_inf_clamped_o         (nan_inf_clamped_o),
    .compression_ratio_code_o  (compression_ratio_code_o),
    .mxint8_en_i               (mxint8_en_i),
    .outlier_auto_promote_en_i (outlier_auto_promote_en_i),
    .outlier_exp_thresh_i      (outlier_exp_thresh_i),
    .auto_promoted_mxint8_o    (auto_promoted_mxint8_o)
  );
endmodule
