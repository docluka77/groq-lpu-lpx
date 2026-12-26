// =============================================================================
// File: rtl/groq_lpu_chip_top.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Commercial Tapeout-Grade Unified Single-Chip LPX SoC Top-Level.
//              Integrates ALL production silicon subsystems into one die:
//                1) DFT-Bypassed 2-FF Async-Assert/Sync-Deassert Reset Syncs
//                   (groq_rst_sync: Always-On CSR domain + Core Soft-Reset)
//                2) Standard APB3 32-Bit Host MMIO Control Plane (groq_csr_ctrl)
//                   with Chip ID, Watchdog Timer (WDT), RW1C Faults, 16-Src IRQ,
//                   LPX Engine Config, and Full Hardware PMU Counter Suite
//                3) Optional Dual-Clock AMBA AXI4-Stream Host CDC Bridge
//                   (groq_axis_dma_bridge + groq_async_fifo_cdc)
//                4) Scatter-Gather PCIe/C2C DMA Engine (groq_pcie_c2c_dma)
//                   with Bank-Level Non-Blocking DMA-Compute Overlap Guard
//                5) Scalable Multi-Superlane 8-Slice Groq LPU Core Array
//                   (P_NUM_SUPERLANES x groq_lpu_top, 2-stage VXM) + IMEM
//                6) Integrated Groq 3 LPX Production Accelerator Engines:
//                     - Disaggregated KV Ingress: Zero-Multiplier FWHT-16
//                       (groq_fwht16_bf16_rotator) -> Pipelined KV Quantizer
//                       (groq_c2c_kv_quant_rx_engine P_PIPE=1, MXINT8 +
//                       Hardware Outlier Auto-Promote) -> Lossless SRAM Write
//                     - OCP MXFP8/NVFP4/W4A8 Microscaling Dot Coprocessor
//                       (groq_mxfp8_nvfp4_dot_engine)
//                     - 16-Lane Bitonic Top-K/Top-P & 8-Node EAGLE-2
//                       Speculative Decode Verifier (groq_spec_decode_tree_sampler)
//                7) Pipelined Cross-Die L*di/dt Power Droop & Thermal Control
//                8) Dragonfly 64B/66B C2C SerDes PCS + Go-Back-N Replay Engine
// =============================================================================
`ifndef GROQ_LPU_CHIP_TOP_SV
`define GROQ_LPU_CHIP_TOP_SV

`include "groq_pkg.sv"
`include "groq_mem_bank_claim.sv"
`include "groq_kv_commit.sv"

module groq_lpu_chip_top #(
  parameter int unsigned P_NUM_SUPERLANES     = 1,
  parameter int unsigned P_MEM_BANKS          = 4,
  parameter int unsigned P_MEM_BANK_ID_W      = 2,
  parameter int unsigned P_MEM_ADDR_W         = 3,
  parameter int unsigned P_IMEM_DEPTH         = 8,
  parameter int unsigned P_IMEM_ADDR_W        = (P_IMEM_DEPTH > 1) ? $clog2(P_IMEM_DEPTH) : 1,
  parameter bit          P_MXM_ENABLE_FP8     = 1'b0,
  parameter bit          P_MXM_ENABLE_FP16    = 1'b0,
  parameter bit          P_VXM_PIPE_STAGE     = 1'b1,
  parameter bit          P_ENABLE_LPX_ENGINES = 1'b1,
  parameter bit          P_ENABLE_AXIS_CDC    = 1'b0,
  parameter bit          P_SPEC_PIPELINE      = 1'b1
) (
  input  logic                                     clk,
  input  logic                                     rst_n,
  input  logic                                     scan_mode_i,

  // ---------------------------------------------------------------------------
  // 1. Standard APB3 32-Bit Host MMIO Control Plane & Interrupt
  // ---------------------------------------------------------------------------
  input  logic                                     csr_psel_i,
  input  logic                                     csr_penable_i,
  input  logic                                     csr_pwrite_i,
  input  logic [11:0]                              csr_paddr_i,
  input  logic [31:0]                              csr_pwdata_i,
  output logic [31:0]                              csr_prdata_o,
  output logic                                     csr_pready_o,
  output logic                                     csr_pslverr_o,
  output logic                                     irq_o,

  // ---------------------------------------------------------------------------
  // 2. Host PCIe Gen5 / NVLink-C2C DMA Ingress (Native + Optional Async AXI-S)
  // ---------------------------------------------------------------------------
  input  logic                                     dma_desc_push_valid_i,
  input  logic [127:0]                             dma_desc_push_data_i,
  output logic                                     dma_desc_push_ready_o,
  input  logic                                     dma_payload_valid_i,
  input  logic [groq_pkg::STREAM_WIDTH-1:0]        dma_payload_data_i,
  input  logic [15:0]                              dma_payload_parity_i,
  output logic                                     dma_payload_ready_o,
  input  logic [7:0]                               dma_superlane_mask_i,

  // Optional Dual-Clock AMBA AXI4-Stream Host Ingress (active when P_ENABLE_AXIS_CDC=1)
  input  logic                                     s_axis_aclk,
  input  logic                                     s_axis_aresetn,
  input  logic                                     s_axis_tvalid,
  output logic                                     s_axis_tready,
  input  logic [groq_pkg::STREAM_WIDTH-1:0]        s_axis_tdata,
  input  logic [15:0]                              s_axis_tkeep,
  input  logic                                     s_axis_tlast,
  input  logic [1:0]                               s_axis_tuser,

  // ---------------------------------------------------------------------------
  // 3. Integrated Groq 3 LPX Disaggregated KV, Microscaling Dot & SpecDecode
  // ---------------------------------------------------------------------------
  // 3A. Disaggregated Prefill->Decode KV-Cache Ingress (FWHT-16 -> KV-Quant -> SRAM)
  input  logic                                     kv_in_valid_i,
  input  logic [127:0]                             kv_in_lo_i,
  input  logic [127:0]                             kv_in_hi_i,
  input  logic [P_MEM_BANK_ID_W-1:0]               kv_in_bank_i,
  input  logic [P_MEM_ADDR_W-1:0]                  kv_in_addr_i,
  output logic                                     kv_out_valid_o,
  output logic [127:0]                             kv_out_vec_o,
  output logic [7:0]                               kv_out_scale_o,
  output logic                                     kv_out_autoprom_o,

  // 3B. OCP MXFP8/NVFP4/W4A8 Microscaling Dot Coprocessor
  input  logic                                     dot_valid_i,
  input  logic                                     dot_accum_en_i,
  input  logic                                     dot_accum_clear_i,
  input  logic [7:0]                               dot_act_scale_i,
  input  logic [7:0]                               dot_wt_scale_i,
  input  logic [127:0]                             dot_act_stream_i,
  input  logic [127:0]                             dot_wt_stream_i,
  output logic                                     dot_valid_o,
  output logic [31:0]                              dot_fp32_o,
  output logic signed [31:0]                       dot_accum_o,

  // 3C. Hardware Top-K/Top-P & 8-Node EAGLE-2 Speculative Decode Verifier
  input  logic                                     spec_valid_i,
  input  logic [127:0]                             spec_logits_i,
  input  logic [127:0]                             spec_token_ids_i,
  input  logic                                     spec_rng_seed_step_i,
  input  logic [23:0]                              spec_tree_parent_i,
  input  logic [63:0]                              spec_tree_draft_prob_i,
  input  logic [63:0]                              spec_tree_target_prob_i,
  input  logic [63:0]                              spec_tree_rand_u_i,
  input  logic [63:0]                              spec_tree_draft_tok_i,
  input  logic [7:0]                               spec_bonus_tok_i,
  output logic                                     spec_valid_o,
  output logic [7:0]                               spec_selected_tok_o,
  output logic [2:0]                               spec_total_emitted_o,
  output logic [39:0]                              spec_committed_toks_o,
  output logic [2:0]                               spec_kv_advance_o,

  // ---------------------------------------------------------------------------
  // 4. Dragonfly Chip-to-Chip (C2C) 64B/66B SerDes Physical Link
  // ---------------------------------------------------------------------------
  input  logic                                     c2c_rx_ts1_seen_i,
  input  logic                                     c2c_rx_ts2_seen_i,
  input  logic                                     c2c_deskew_done_i,
  input  logic                                     c2c_retrain_req_i,
  input  logic                                     c2c_nack_req_i,
  input  logic [1:0]                               c2c_nack_seq_i,
  input  logic [15:0]                              c2c_rx_tx_timestamp_i,
  input  logic [7:0]                               c2c_rx_crc8_i,
  input  logic                                     phy_rx_valid_i,
  input  logic [161:0]                             phy_rx_frame_i,

  output logic                                     phy_tx_valid_o,
  output logic [161:0]                             phy_tx_frame_o,
  output logic                                     c2c_link_up_o,
  output logic                                     c2c_replay_active_o,
  output logic                                     c2c_nack_req_o,
  output logic [1:0]                               c2c_nack_seq_o,

  // ---------------------------------------------------------------------------
  // 5. Stream Fabric Observability & Registered Hardware Telemetry Pins
  // ---------------------------------------------------------------------------
  output logic                                     obs_east_valid_o,
  output logic [groq_pkg::STREAM_WIDTH-1:0]        obs_east_data_o,
  output logic                                     obs_west_valid_o,
  output logic [groq_pkg::STREAM_WIDTH-1:0]        obs_west_data_o,
  output logic [groq_pkg::NUM_SLICES-1:0]          slice_halted_o,
  output logic [12:0]                              fault_flags_o,
  output logic [7:0]                               droop_bleed_mask_o,
  output logic                                     emerg_throttle_o,
  // Hold valid and payload until ready. Pending includes in-flight blocks.
  output logic                                     kv_in_ready_o,
  output logic                                     kv_pending_o
);

  // ---------------------------------------------------------------------------
  // 1. CSR Control Wires & DFT-Bypassed 2-FF Reset Synchronizers
  // ---------------------------------------------------------------------------
  logic                          csr_soft_rst;
  logic                          csr_icu_enable;
  logic [3:0]                    csr_local_chip_id;
  logic                          csr_c2c_link_en;
  logic                          csr_c2c_scramble_en;
  logic                          csr_droop_en;
  logic                          csr_mbist_en;
  logic                          csr_icu_dispatch;
  logic                          csr_mem_err_inj_en;
  logic [P_MEM_BANKS-1:0]        csr_mem_sleep_n;
  logic [15:0]                   csr_exp_flight_cyc;
  logic                          csr_realsync_adj_en;
  logic signed [15:0]            csr_realsync_adj_val;
  logic [7:0]                    csr_droop_max_didt;
  logic [7:0]                    csr_droop_prewarm_tgt;
  logic                          csr_droop_prewarm_hint;
  logic [11:0]                   csr_droop_vdd_nom;
  logic [11:0]                   csr_droop_emerg_thresh;
  logic [P_MEM_BANKS-1:0]        csr_repair_en_w, csr_repair_en_e;
  logic [P_MEM_ADDR_W-1:0]       csr_repair_addr_w, csr_repair_addr_e;
  logic [143:0]                  csr_mem_err_inj_mask;
  logic [2:0]                    csr_obs_slice_sel;
  logic [3:0]                    csr_obs_stream_sel;

  // LPX Engine & WDT Control Wires from CSR
  logic                          csr_wdt_fault;
  logic                          csr_dma_overlap_en;
  logic                          csr_kv_fwht_en;
  logic [1:0]                    csr_kv_quant_mode;
  logic                          csr_kv_mxint8_en;
  logic                          csr_kv_autopromote_en;
  logic                          csr_kv_sram_hemi;
  logic [7:0]                    csr_kv_outlier_thresh;
  logic [2:0]                    csr_dot_mode;
  logic                          csr_dot_zero_skip_en;
  logic [1:0]                    csr_spec_op_mode;
  logic [3:0]                    csr_spec_top_k;
  logic [7:0]                    csr_spec_inv_temp;
  logic [15:0]                   csr_spec_top_p_thresh;
  logic [7:0]                    csr_spec_rng_thresh;
  logic                          csr_sram_scrub_en;

  logic aon_rst_n;
  logic core_rst_n;

  groq_rst_sync #(.P_STAGES(2)) u_aon_rst_sync (
    .clk          (clk),
    .raw_rst_n_i  (rst_n),
    .soft_rst_i   (1'b0),
    .scan_mode_i  (scan_mode_i),
    .rst_sync_n_o (aon_rst_n)
  );

  groq_rst_sync #(.P_STAGES(2)) u_core_rst_sync (
    .clk          (clk),
    .raw_rst_n_i  (rst_n),
    .soft_rst_i   (csr_soft_rst),
    .scan_mode_i  (scan_mode_i),
    .rst_sync_n_o (core_rst_n)
  );

  // ---------------------------------------------------------------------------
  // 2. Optional Dual-Clock AMBA AXI4-Stream CDC Bridge -> Scatter-Gather DMA
  // ---------------------------------------------------------------------------
  logic                                     mux_desc_valid;
  logic [127:0]                             mux_desc_data;
  logic                                     mux_desc_ready;
  logic                                     mux_pay_valid;
  logic [groq_pkg::STREAM_WIDTH-1:0]        mux_pay_data;
  logic [15:0]                              mux_pay_parity;
  logic                                     mux_pay_ready;
  logic                                     cdc_fifo_full;
  logic                                     cdc_fifo_empty;
  logic [15:0]                              axis_pkts_rx_unused;
  logic [15:0]                              axis_beats_rx_unused;

  generate
    if (P_ENABLE_AXIS_CDC) begin : gen_axis_cdc_bridge
      groq_axis_dma_bridge #(
        .P_ASYNC_CDC    (1'b1),
        .P_FIFO_ADDR_W  (3),
        .P_STREAM_WIDTH (groq_pkg::STREAM_WIDTH)
      ) u_axis_bridge (
        .s_axis_aclk           (s_axis_aclk),
        .s_axis_aresetn        (s_axis_aresetn),
        .s_axis_tvalid         (s_axis_tvalid),
        .s_axis_tready         (s_axis_tready),
        .s_axis_tdata          (s_axis_tdata),
        .s_axis_tkeep          (s_axis_tkeep),
        .s_axis_tlast          (s_axis_tlast),
        .s_axis_tuser          (s_axis_tuser),
        .core_clk              (clk),
        .core_rst_n            (core_rst_n),
        .dma_desc_push_valid_o (mux_desc_valid),
        .dma_desc_push_data_o  (mux_desc_data),
        .dma_desc_push_ready_i (mux_desc_ready),
        .dma_payload_valid_o   (mux_pay_valid),
        .dma_payload_data_o    (mux_pay_data),
        .dma_payload_parity_o  (mux_pay_parity),
        .dma_payload_ready_i   (mux_pay_ready),
        .cdc_fifo_full_o       (cdc_fifo_full),
        .cdc_fifo_empty_o      (cdc_fifo_empty),
        .axis_pkts_rx_o        (axis_pkts_rx_unused),
        .axis_beats_rx_o       (axis_beats_rx_unused)
      );
      assign dma_desc_push_ready_o = 1'b0;
      assign dma_payload_ready_o   = 1'b0;
      wire _unused_native_dma = &{1'b0, dma_desc_push_valid_i, dma_desc_push_data_i,
                                  dma_payload_valid_i, dma_payload_data_i, dma_payload_parity_i};
    end else begin : gen_native_dma_ingress
      assign mux_desc_valid        = dma_desc_push_valid_i;
      assign mux_desc_data         = dma_desc_push_data_i;
      assign dma_desc_push_ready_o = mux_desc_ready;
      assign mux_pay_valid         = dma_payload_valid_i;
      assign mux_pay_data          = dma_payload_data_i;
      assign mux_pay_parity        = dma_payload_parity_i;
      assign dma_payload_ready_o   = mux_pay_ready;
      assign s_axis_tready         = 1'b0;
      assign cdc_fifo_full         = 1'b0;
      assign cdc_fifo_empty        = 1'b1;
      assign axis_pkts_rx_unused   = 16'd0;
      assign axis_beats_rx_unused  = 16'd0;
      wire _unused_axis = &{1'b0, s_axis_aclk, s_axis_aresetn, s_axis_tvalid,
                            s_axis_tdata, s_axis_tkeep, s_axis_tlast, s_axis_tuser};
    end
  endgenerate

  // ---------------------------------------------------------------------------
  // 3. Integrated Groq 3 LPX Production Engines (FWHT-16 -> KV-Quant, Dot, Spec)
  // ---------------------------------------------------------------------------
  logic kv_space;
  wire kv_bank_ok = {1'b0, kv_in_bank_i} < (P_MEM_BANK_ID_W+1)'(P_MEM_BANKS);
  assign kv_in_ready_o = P_ENABLE_LPX_ENGINES && core_rst_n && kv_space && kv_bank_ok;
  wire kv_accept = kv_in_valid_i && kv_in_ready_o;
  logic                           kv_fwht_nan_bypass;
  logic                           kv_q_sram_wr_en;
  logic [P_MEM_BANK_ID_W-1:0]     kv_q_sram_bank;
  logic [P_MEM_ADDR_W-1:0]        kv_q_sram_addr;
  logic [127:0]                   kv_q_vec;
  logic                           kv_q_valid;
  logic [7:0]                     kv_q_scale;
  logic                           kv_q_autoprom;
  logic                           lpx_dot_valid;
  logic [31:0]                    lpx_dot_fp32;
  logic signed [31:0]             lpx_dot_accum;
  logic                           lpx_spec_valid;
  logic [7:0]                     lpx_spec_sel_tok;
  logic [2:0]                     lpx_spec_total_emit;
  logic [39:0]                    lpx_spec_comm_toks;
  logic [2:0]                     lpx_spec_kv_adv;

  generate
    if (P_ENABLE_LPX_ENGINES) begin : gen_lpx_engines
      // 3A. Disaggregated KV Ingress Pipeline: FWHT-16 (2 cyc) -> KV Quant Pipe2 (2 cyc)
      logic                           fwht_v;
      logic [127:0]                   fwht_lo, fwht_hi;
      logic [7:0]                     fwht_emax_unused;
      logic [P_MEM_BANK_ID_W-1:0]     kv_bk_d1_q, kv_bk_d2_q;
      logic [P_MEM_ADDR_W-1:0]        kv_ad_d1_q, kv_ad_d2_q;
      logic [4:0]                     kv_zlanes_unused;
      logic                           kv_nan_clamp_unused;
      logic [1:0]                     kv_comp_unused;

      always_ff @(posedge clk or negedge core_rst_n) begin
        if (!core_rst_n) begin
          kv_bk_d1_q <= '0;
          kv_bk_d2_q <= '0;
          kv_ad_d1_q <= '0;
          kv_ad_d2_q <= '0;
        end else begin
          kv_bk_d1_q <= kv_in_bank_i;
          kv_bk_d2_q <= kv_bk_d1_q;
          kv_ad_d1_q <= kv_in_addr_i;
          kv_ad_d2_q <= kv_ad_d1_q;
        end
      end

      groq_fwht16_bf16_rotator u_kv_fwht16 (
        .clk              (clk),
        .rst_n            (core_rst_n),
        .valid_i          (kv_accept),
        .bypass_i         (!csr_kv_fwht_en),
        .bf16_in_lo_i     (kv_in_lo_i),
        .bf16_in_hi_i     (kv_in_hi_i),
        .valid_o          (fwht_v),
        .bf16_out_lo_o    (fwht_lo),
        .bf16_out_hi_o    (fwht_hi),
        .in_emax_o        (fwht_emax_unused),
        .nan_inf_bypass_o (kv_fwht_nan_bypass)
      );

      groq_c2c_kv_quant_rx_engine #(
        .P_NUM_LANES  (16),
        .P_BANK_W     (P_MEM_BANK_ID_W),
        .P_ADDR_W     (P_MEM_ADDR_W),
        .P_PIPE_STAGE (1'b1)
      ) u_kv_quant_rx (
        .clk                      (clk),
        .rst_n                    (core_rst_n),
        .valid_i                  (fwht_v),
        .quant_mode_i             (csr_kv_quant_mode),
        .kv_in_lo_i               (fwht_lo),
        .kv_in_hi_i               (fwht_hi),
        .target_sram_bank_i       (kv_bk_d2_q),
        .target_sram_addr_i       (kv_ad_d2_q),
        .valid_o                  (kv_q_valid),
        .quant_vec_o              (kv_q_vec),
        .scale_e8m0_o             (kv_q_scale),
        .sram_wr_en_o             (kv_q_sram_wr_en),
        .sram_wr_bank_o           (kv_q_sram_bank),
        .sram_wr_addr_o           (kv_q_sram_addr),
        .zero_lanes_cnt_o         (kv_zlanes_unused),
        .nan_inf_clamped_o        (kv_nan_clamp_unused),
        .compression_ratio_code_o (kv_comp_unused),
        .mxint8_en_i              (csr_kv_mxint8_en),
        .outlier_auto_promote_en_i(csr_kv_autopromote_en),
        .outlier_exp_thresh_i     (csr_kv_outlier_thresh),
        .auto_promoted_mxint8_o   (kv_q_autoprom)
      );

      // 3B. OCP MXFP8 / NVFP4 / W4A8 Microscaling Dot Coprocessor
      logic signed [31:0] dot_unacc_unused;
      logic [5:0]         dot_zlanes_unused;
      logic               dot_blk_zskip_unused, dot_nan_unused;

      groq_mxfp8_nvfp4_dot_engine #(.P_LANES(16)) u_lpx_dot (
        .clk                  (clk),
        .rst_n                (core_rst_n),
        .valid_i              (dot_valid_i),
        .mode_i               (csr_dot_mode),
        .zero_skip_en_i       (csr_dot_zero_skip_en),
        .accum_en_i           (dot_accum_en_i),
        .accum_clear_i        (dot_accum_clear_i),
        .act_scale_e8m0_i     (dot_act_scale_i),
        .wt_scale_e8m0_i      (dot_wt_scale_i),
        .act_stream_i         (dot_act_stream_i),
        .wt_stream_i          (dot_wt_stream_i),
        .valid_o              (lpx_dot_valid),
        .unaccum_dot_o        (dot_unacc_unused),
        .dot_accum_o          (lpx_dot_accum),
        .dot_fp32_o           (lpx_dot_fp32),
        .zero_skip_lanes_o    (dot_zlanes_unused),
        .block_zero_skipped_o (dot_blk_zskip_unused),
        .nan_inf_flag_o       (dot_nan_unused)
      );

      // 3C. 16-Lane Bitonic Top-K/Top-P & 8-Node EAGLE-2 Speculative Verifier
      logic [7:0]   spec_sel_logit_unused;
      logic [127:0] spec_slogits_unused, spec_stoks_unused;
      logic [15:0]  spec_nuc_mask_unused;
      logic [7:0]   spec_acc_mask_unused;
      logic [2:0]   spec_best_leaf_unused, spec_acc_len_unused;
      logic [31:0]  spec_prng_unused;

      groq_spec_sampler_pipe #(
        .P_PIPELINE (P_SPEC_PIPELINE)
      ) u_lpx_spec_sampler (
        .clk                    (clk),
        .rst_n                  (core_rst_n),
        .valid_i                (spec_valid_i),
        .op_mode_i              (csr_spec_op_mode),
        .logits_i               (spec_logits_i),
        .token_ids_i            (spec_token_ids_i),
        .top_k_i                (csr_spec_top_k),
        .inv_temp_i             (csr_spec_inv_temp),
        .top_p_thresh_i         (csr_spec_top_p_thresh),
        .rng_seed_step_i        (spec_rng_seed_step_i),
        .rng_threshold_i        (csr_spec_rng_thresh),
        .tree_parent_idx_i      (spec_tree_parent_i),
        .tree_draft_prob_i      (spec_tree_draft_prob_i),
        .tree_target_prob_i     (spec_tree_target_prob_i),
        .tree_rand_u_i          (spec_tree_rand_u_i),
        .tree_draft_tok_i       (spec_tree_draft_tok_i),
        .bonus_tok_i            (spec_bonus_tok_i),
        .valid_o                (lpx_spec_valid),
        .selected_token_o       (lpx_spec_sel_tok),
        .selected_logit_o       (spec_sel_logit_unused),
        .sorted_logits_o        (spec_slogits_unused),
        .sorted_tokens_o        (spec_stoks_unused),
        .nucleus_mask_o         (spec_nuc_mask_unused),
        .accepted_node_mask_o   (spec_acc_mask_unused),
        .best_leaf_idx_o        (spec_best_leaf_unused),
        .accepted_draft_len_o   (spec_acc_len_unused),
        .total_emitted_tokens_o (lpx_spec_total_emit),
        .committed_tokens_o     (lpx_spec_comm_toks),
        .kv_ring_advance_o      (lpx_spec_kv_adv),
        .prng_state_o           (spec_prng_unused)
      );

      wire _unused_lpx = &{1'b0, fwht_emax_unused, kv_zlanes_unused, kv_nan_clamp_unused, kv_comp_unused,
                           dot_unacc_unused, dot_zlanes_unused, dot_blk_zskip_unused, dot_nan_unused,
                           spec_sel_logit_unused, spec_slogits_unused, spec_stoks_unused, spec_nuc_mask_unused,
                           spec_acc_mask_unused, spec_best_leaf_unused, spec_acc_len_unused, spec_prng_unused};
    end else begin : gen_no_lpx_engines
      assign kv_fwht_nan_bypass  = 1'b0;
      assign kv_q_sram_wr_en     = 1'b0;
      assign kv_q_sram_bank      = '0;
      assign kv_q_sram_addr      = '0;
      assign kv_q_vec            = 128'd0;
      assign kv_q_valid          = 1'b0;
      assign kv_q_scale          = 8'd0;
      assign kv_q_autoprom       = 1'b0;
      assign lpx_dot_valid       = 1'b0;
      assign lpx_dot_fp32        = 32'd0;
      assign lpx_dot_accum       = 32'sd0;
      assign lpx_spec_valid      = 1'b0;
      assign lpx_spec_sel_tok    = 8'd0;
      assign lpx_spec_total_emit = 3'd0;
      assign lpx_spec_comm_toks  = 40'd0;
      assign lpx_spec_kv_adv     = 3'd0;
      wire _unused_lpx_in = &{1'b0, kv_in_valid_i, kv_in_lo_i, kv_in_hi_i, kv_in_bank_i, kv_in_addr_i,
                              dot_valid_i, dot_accum_en_i, dot_accum_clear_i, dot_act_scale_i, dot_wt_scale_i,
                              dot_act_stream_i, dot_wt_stream_i, spec_valid_i, spec_logits_i, spec_token_ids_i,
                              spec_rng_seed_step_i, spec_tree_parent_i, spec_tree_draft_prob_i,
                              spec_tree_target_prob_i, spec_tree_rand_u_i, spec_tree_draft_tok_i, spec_bonus_tok_i};
    end
  endgenerate

  assign kv_out_valid_o        = kv_q_valid;
  assign kv_out_vec_o          = kv_q_vec;
  assign kv_out_scale_o        = kv_q_scale;
  assign kv_out_autoprom_o     = kv_q_autoprom;
  assign dot_valid_o           = lpx_dot_valid;
  assign dot_fp32_o            = lpx_dot_fp32;
  assign dot_accum_o           = lpx_dot_accum;
  assign spec_valid_o          = lpx_spec_valid;
  assign spec_selected_tok_o   = lpx_spec_sel_tok;
  assign spec_total_emitted_o  = lpx_spec_total_emit;
  assign spec_committed_toks_o = lpx_spec_comm_toks;
  assign spec_kv_advance_o     = lpx_spec_kv_adv;

  // ---------------------------------------------------------------------------
  // 4. Shared 8-Slice 144-Bit VLIW IMEM + Bank-Level Non-Blocking DMA Control
  // ---------------------------------------------------------------------------
  logic        dma_imem_wr_en;
  logic [2:0]  dma_imem_wr_slice;
  logic [15:0] dma_imem_wr_addr;
  logic [groq_pkg::VLIW_INSTR_BITS-1:0] dma_imem_wr_data;
  logic        dma_mem_w_wr_en, dma_mem_e_wr_en;
  logic [P_MEM_BANK_ID_W-1:0] dma_mem_w_bank, dma_mem_e_bank;
  logic [P_MEM_ADDR_W-1:0]    dma_mem_w_addr, dma_mem_e_addr;
  logic [groq_pkg::STREAM_WIDTH-1:0] dma_mem_w_data, dma_mem_e_data;
  logic        dma_busy, dma_window_stall, dma_parity_err, dma_done_irq;
  logic [7:0]  dma_completed_desc_cnt;
  logic [15:0] dma_beats_transferred;
  logic [15:0] chip_cycle_lo_q;
  logic        dma_full_unused, dma_empty_unused;
  logic [1:0]  dma_head_unused, dma_tail_unused;
  logic [2:0]  dma_cnt_unused;

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) chip_cycle_lo_q <= 16'd0;
    else             chip_cycle_lo_q <= chip_cycle_lo_q + 16'd1;
  end

  // Resolve both MEM opcodes from IMEM while the ICU decides whether to
  // issue. The shared instruction is indexed by superlane zero.
  logic [P_NUM_SUPERLANES-1:0][groq_pkg::NUM_SLICES-1:0] sl_vliw_valid;
  logic dma_w_hit, dma_e_hit, kv_w_hit, kv_e_hit;
  logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::VLIW_INSTR_BITS-1:0] imem_bundle;

  // All superlanes see the same fetched bundle. A KV broadcast waits
  // for every destination to release its local single-port bank.
  logic issue_w, issue_e;
  always_comb begin
    issue_w = 1'b0;
    issue_e = 1'b0;
    for (int i = 0; i < P_NUM_SUPERLANES; i++) begin
      issue_w |= sl_vliw_valid[i][groq_pkg::SLICE_MEM_W];
      issue_e |= sl_vliw_valid[i][groq_pkg::SLICE_MEM_E];
    end
  end
  wire [P_MEM_BANKS-1:0] awake_w = csr_mem_sleep_n &
    ((issue_w && imem_bundle[groq_pkg::SLICE_MEM_W][135:132] == groq_pkg::MEM_BANK_SLEEP)
      ? ~imem_bundle[groq_pkg::SLICE_MEM_W][16 +: P_MEM_BANKS] : '1);
  wire [P_MEM_BANKS-1:0] awake_e = csr_mem_sleep_n &
    ((issue_e && imem_bundle[groq_pkg::SLICE_MEM_E][135:132] == groq_pkg::MEM_BANK_SLEEP)
      ? ~imem_bundle[groq_pkg::SLICE_MEM_E][16 +: P_MEM_BANKS] : '1);

  // Preserve the existing N+4 sampling of HEMI. Once presented, even a
  // blocked request retains its original destination through CSR changes.
  logic kv_head_valid, kv_head_east, kv_grant;
  logic [P_MEM_BANK_ID_W-1:0] kv_head_bank;
  logic [P_MEM_ADDR_W-1:0] kv_head_addr;
  logic [127:0] kv_head_vec;
  groq_kv_commit #(.P_WIDTH(1 + P_MEM_BANK_ID_W + P_MEM_ADDR_W + 128)) u_kv_commit (
    .clk_i          (clk),
    .rst_ni         (core_rst_n),
    .accept_i       (kv_accept),
    .return_valid_i (kv_q_sram_wr_en),
    .return_data_i  ({csr_kv_sram_hemi, kv_q_sram_bank, kv_q_sram_addr, kv_q_vec}),
    .grant_i        (kv_grant),
    .space_o        (kv_space),
    .pending_o      (kv_pending_o),
    .valid_o        (kv_head_valid),
    .data_o         ({kv_head_east, kv_head_bank, kv_head_addr, kv_head_vec})
  );

  groq_mem_bank_claim #(
    .P_BANKS     (P_MEM_BANKS),
    .P_BANK_ID_W (P_MEM_BANK_ID_W)
  ) u_claim_w (
    .op_i        (imem_bundle[groq_pkg::SLICE_MEM_W][135:132]),
    .primary_i   (imem_bundle[groq_pkg::SLICE_MEM_W][56 + P_MEM_ADDR_W +: P_MEM_BANK_ID_W]),
    .dual_read_i (imem_bundle[groq_pkg::SLICE_MEM_W][48 +: P_MEM_BANK_ID_W]),
    .dma_bank_i  (dma_mem_w_bank),
    .kv_bank_i   (kv_head_bank),
    .issue_i     (issue_w),
    .dma_hit_o   (dma_w_hit),
    .kv_hit_o    (kv_w_hit)
  );

  groq_mem_bank_claim #(
    .P_BANKS     (P_MEM_BANKS),
    .P_BANK_ID_W (P_MEM_BANK_ID_W)
  ) u_claim_e (
    .op_i        (imem_bundle[groq_pkg::SLICE_MEM_E][135:132]),
    .primary_i   (imem_bundle[groq_pkg::SLICE_MEM_E][56 + P_MEM_ADDR_W +: P_MEM_BANK_ID_W]),
    .dual_read_i (imem_bundle[groq_pkg::SLICE_MEM_E][48 +: P_MEM_BANK_ID_W]),
    .dma_bank_i  (dma_mem_e_bank),
    .kv_bank_i   (kv_head_bank),
    .issue_i     (issue_e),
    .dma_hit_o   (dma_e_hit),
    .kv_hit_o    (kv_e_hit)
  );

  // The SRAM belongs to March until enable is deasserted, even after DONE.
  // DMA is blocked by a KV transfer only on the side that actually writes.
  assign kv_grant = core_rst_n && !csr_mbist_en &&
                    (kv_head_east ? (awake_e[kv_head_bank] && !kv_e_hit) :
                                    (awake_w[kv_head_bank] && !kv_w_hit));
  wire kv_w_wr_fire   = kv_head_valid && !kv_head_east && kv_grant;
  wire kv_e_wr_fire   = kv_head_valid &&  kv_head_east && kv_grant;
  wire dma_vliw_win   = csr_dma_overlap_en ? 1'b0 : (csr_icu_enable && !(&slice_halted_o));
  wire dma_w_bank_blk = !awake_w[dma_mem_w_bank] || (csr_dma_overlap_en && dma_w_hit) || kv_w_wr_fire;
  wire dma_e_bank_blk = !awake_e[dma_mem_e_bank] || (csr_dma_overlap_en && dma_e_hit) || kv_e_wr_fire;

  groq_pcie_c2c_dma #(
    .P_STREAM_WIDTH (groq_pkg::STREAM_WIDTH),
    .P_VLIW_BITS    (groq_pkg::VLIW_INSTR_BITS),
    .P_RING_DEPTH   (4),
    .P_BANK_ID_W    (P_MEM_BANK_ID_W),
    .P_MEM_ADDR_W   (P_MEM_ADDR_W)
  ) u_host_dma (
    .clk                  (clk),
    .rst_n                (core_rst_n),
    .global_cycle_i       (chip_cycle_lo_q),
    .vliw_active_window_i (dma_vliw_win),
    .vliw_sram_busy_i     (csr_mbist_en),
    .vliw_sram_w_busy_i   (dma_w_bank_blk),
    .vliw_sram_e_busy_i   (dma_e_bank_blk),
    .desc_push_valid_i    (mux_desc_valid),
    .desc_push_data_i     (mux_desc_data),
    .desc_push_ready_o    (mux_desc_ready),
    .full_o               (dma_full_unused),
    .empty_o              (dma_empty_unused),
    .head_ptr_o           (dma_head_unused),
    .tail_ptr_o           (dma_tail_unused),
    .desc_count_o         (dma_cnt_unused),
    .dma_payload_valid_i  (mux_pay_valid),
    .dma_payload_data_i   (mux_pay_data),
    .dma_payload_parity_i (mux_pay_parity),
    .dma_payload_ready_o  (mux_pay_ready),
    .imem_wr_en_o         (dma_imem_wr_en),
    .imem_wr_slice_o      (dma_imem_wr_slice),
    .imem_wr_addr_o       (dma_imem_wr_addr),
    .imem_wr_data_o       (dma_imem_wr_data),
    .host_mem_w_wr_en_o   (dma_mem_w_wr_en),
    .host_mem_w_bank_o    (dma_mem_w_bank),
    .host_mem_w_addr_o    (dma_mem_w_addr),
    .host_mem_w_data_o    (dma_mem_w_data),
    .host_mem_e_wr_en_o   (dma_mem_e_wr_en),
    .host_mem_e_bank_o    (dma_mem_e_bank),
    .host_mem_e_addr_o    (dma_mem_e_addr),
    .host_mem_e_data_o    (dma_mem_e_data),
    .dma_busy_o           (dma_busy),
    .dma_window_stall_o   (dma_window_stall),
    .payload_parity_err_o (dma_parity_err),
    .dma_done_irq_o       (dma_done_irq),
    .completed_desc_cnt_o (dma_completed_desc_cnt),
    .beats_transferred_o  (dma_beats_transferred)
  );

  localparam bit USE_PC_ROW = (P_IMEM_DEPTH == 8 && P_IMEM_ADDR_W == 3);
  logic [groq_pkg::NUM_SLICES-1:0][15:0] sl0_pc_slice;
  logic [groq_pkg::NUM_SLICES-1:0][7:0]  sl0_pc_row;
  logic [groq_pkg::NUM_SLICES-1:0]       imem_pc_oob;
  wire imem_oob_fault = |imem_pc_oob;

  groq_lpu_imem #(
    .P_NUM_SLICES (groq_pkg::NUM_SLICES),
    .P_DEPTH      (P_IMEM_DEPTH),
    .P_ADDR_W     (P_IMEM_ADDR_W),
    .P_PC_ROW     (USE_PC_ROW)
  ) u_imem (
    .clk        (clk),
    .rst_n      (core_rst_n),
    .wr_en_i    (dma_imem_wr_en),
    .wr_slice_i (dma_imem_wr_slice),
    .wr_addr_i  (dma_imem_wr_addr[P_IMEM_ADDR_W-1:0]),
    .wr_data_i  (dma_imem_wr_data),
    .pc_slice_i (sl0_pc_slice),
    .pc_row_i   (sl0_pc_row),
    .bundle_o   (imem_bundle),
    .pc_oob_o   (imem_pc_oob)
  );

  // ---------------------------------------------------------------------------
  // 5. Scalable Multi-Superlane 8-Slice Groq LPU Array (Lockstep SIMD/VLIW)
  // ---------------------------------------------------------------------------
  logic [P_NUM_SUPERLANES-1:0][groq_pkg::NUM_SLICES-1:0]       sl_halted;
  logic [P_NUM_SUPERLANES-1:0][1:0]                            sl_ecc_sec;
  logic [P_NUM_SUPERLANES-1:0][1:0]                            sl_ecc_ded;
  logic [P_NUM_SUPERLANES-1:0][1:0]                            sl_bank_conflict;
  logic [P_NUM_SUPERLANES-1:0]                                 sl_collision_sticky;
  logic [P_NUM_SUPERLANES-1:0]                                 sl_realsync_drift;
  logic [P_NUM_SUPERLANES-1:0]                                 sl_nim_crc_err;
  logic [P_NUM_SUPERLANES-1:0]                                 sl_mbist_done;
  logic [P_NUM_SUPERLANES-1:0]                                 sl_mbist_fail;
  logic [P_NUM_SUPERLANES-1:0][4:0]                            sl_zero_skip_w;
  logic [P_NUM_SUPERLANES-1:0][4:0]                            sl_zero_skip_e;

  logic                                     nim_tx_valid;
  logic [groq_pkg::STREAM_WIDTH-1:0]        nim_tx_data;
  logic [15:0]                              nim_tx_timestamp;
  logic [3:0]                               nim_tx_dst_chip;
  logic [7:0]                               nim_tx_crc8;
  logic [1:0]                               nim_tx_port_sel;
  logic [63:0]                              sl0_realsync_time;
  logic signed [15:0]                       sl0_vxm_reduce_sum;
  logic signed [7:0]                        sl0_vxm_reduce_max;
  logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::NUM_EAST_STREAMS-1:0]                            sl0_stream_valid_east;
  logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::NUM_EAST_STREAMS-1:0][groq_pkg::STREAM_WIDTH-1:0] sl0_stream_data_east;
  logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::NUM_WEST_STREAMS-1:0]                            sl0_stream_valid_west;
  logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::NUM_WEST_STREAMS-1:0][groq_pkg::STREAM_WIDTH-1:0] sl0_stream_data_west;

  logic                                     pcs_rx_valid;
  logic [groq_pkg::STREAM_WIDTH-1:0]        pcs_rx_data;
  logic [3:0]                               pcs_rx_dst_chip;
  logic                                     pcs_rx_crc16_err;
  logic                                     pcs_rx_sync_err;

  wire effective_icu_en = csr_icu_dispatch && (csr_dma_overlap_en || !dma_busy);

  for (genvar sl = 0; sl < P_NUM_SUPERLANES; sl++) begin : gen_superlane
    logic [groq_pkg::NUM_SLICES-1:0][15:0] pc_sl;
    logic [groq_pkg::NUM_SLICES-1:0][7:0]  pc_row_sl;
    logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::VLIW_INSTR_BITS-1:0] vliw_bndl_sl;
    logic [groq_pkg::NUM_SLICES-1:0]       fetch_en_unused, barrier_wait_unused;
    logic                                  coll_fault_unused, bar_rel_unused, dsk_rel_unused;
    logic                                  mul_gate_unused, lut_gate_unused;
    logic [15:0]                           bar_cnt_unused, gated_hop_unused;
    logic signed [15:0]                    skew_unused;
    logic [63:0]                           rs_time_sl;
    logic                                  tx_v_sl;
    logic [groq_pkg::STREAM_WIDTH-1:0]     tx_d_sl;
    logic [15:0]                           tx_ts_sl;
    logic [3:0]                            tx_dst_sl;
    logic [7:0]                            tx_crc_sl;
    logic [1:0]                            tx_port_sl;
    logic signed [15:0]                    vxm_sum_sl;
    logic signed [7:0]                     vxm_max_sl;
    logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::NUM_EAST_STREAMS-1:0]                            ev_sl;
    logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::NUM_EAST_STREAMS-1:0][groq_pkg::STREAM_WIDTH-1:0] ed_sl;
    logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::NUM_WEST_STREAMS-1:0]                            wv_sl;
    logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::NUM_WEST_STREAMS-1:0][groq_pkg::STREAM_WIDTH-1:0] wd_sl;

    wire sl_dma_sel = (P_NUM_SUPERLANES == 1) ? 1'b1 : dma_superlane_mask_i[sl % 8];

    wire                               sram_w_wr_en   = kv_w_wr_fire || (dma_mem_w_wr_en && sl_dma_sel);
    wire [P_MEM_BANK_ID_W-1:0]         sram_w_wr_bank = kv_w_wr_fire ? kv_head_bank : dma_mem_w_bank;
    wire [P_MEM_ADDR_W-1:0]            sram_w_wr_addr = kv_w_wr_fire ? kv_head_addr : dma_mem_w_addr;
    wire [groq_pkg::STREAM_WIDTH-1:0]  sram_w_wr_data = kv_w_wr_fire ? kv_head_vec       : dma_mem_w_data;

    wire                               sram_e_wr_en   = kv_e_wr_fire || (dma_mem_e_wr_en && sl_dma_sel);
    wire [P_MEM_BANK_ID_W-1:0]         sram_e_wr_bank = kv_e_wr_fire ? kv_head_bank : dma_mem_e_bank;
    wire [P_MEM_ADDR_W-1:0]            sram_e_wr_addr = kv_e_wr_fire ? kv_head_addr : dma_mem_e_addr;
    wire [groq_pkg::STREAM_WIDTH-1:0]  sram_e_wr_data = kv_e_wr_fire ? kv_head_vec       : dma_mem_e_data;

    groq_lpu_top #(
      .P_MEM_BANKS       (P_MEM_BANKS),
      .P_MEM_BANK_ID_W   (P_MEM_BANK_ID_W),
      .P_MEM_ADDR_W      (P_MEM_ADDR_W),
      .P_SNAPSHOT        (1'b0),
      .P_MXM_ENABLE_FP8  (P_MXM_ENABLE_FP8),
      .P_MXM_ENABLE_FP16 (P_MXM_ENABLE_FP16),
      .P_VXM_PIPE_STAGE  (P_VXM_PIPE_STAGE),
      .P_PC_ROW          (USE_PC_ROW && sl == 0)
    ) u_lpu_core (
      .clk                      (clk),
      .rst_n                    (core_rst_n),
      .icu_enable_i             (effective_icu_en),
      .imem_vliw_bundle_i       (imem_bundle),
      .imem_fetch_en_o          (fetch_en_unused),
      .pc_slice_o               (pc_sl),
      .pc_row_o                 (pc_row_sl),
      .slice_vliw_valid_o       (sl_vliw_valid[sl]),
      .slice_vliw_bundle_o      (vliw_bndl_sl),
      .slice_halted_o           (sl_halted[sl]),
      /* verilator lint_off WIDTHCONCAT */
      .ext_east_inject_en_i     ('0),
      .ext_east_inject_data_i   ('0),
      .ext_west_inject_en_i     ('0),
      .ext_west_inject_data_i   ('0),
      /* verilator lint_on WIDTHCONCAT */
      .ext_overwrite_allow_i    (1'b0),
      .stream_valid_east_o      (ev_sl),
      .stream_data_east_o       (ed_sl),
      .stream_valid_west_o      (wv_sl),
      .stream_data_west_o       (wd_sl),
      .host_mem_w_wr_en_i       (sram_w_wr_en),
      .host_mem_w_bank_i        (sram_w_wr_bank),
      .host_mem_w_addr_i        (sram_w_wr_addr),
      .host_mem_w_data_i        (sram_w_wr_data),
      .host_mem_e_wr_en_i       (sram_e_wr_en),
      .host_mem_e_bank_i        (sram_e_wr_bank),
      .host_mem_e_addr_i        (sram_e_wr_addr),
      .host_mem_e_data_i        (sram_e_wr_data),
      .mem_err_inject_en_i      (csr_mem_err_inj_en),
      .mem_err_inject_mask_i    (csr_mem_err_inj_mask),
      .local_chip_id_i          (csr_local_chip_id),
      .expected_flight_cycles_i (csr_exp_flight_cyc),
      .realsync_ext_adj_en_i    (csr_realsync_adj_en),
      .realsync_ext_adj_val_i   (csr_realsync_adj_val),
      .c2c_rx_valid_i           (pcs_rx_valid),
      .c2c_rx_data_i            (pcs_rx_data),
      .c2c_rx_tx_timestamp_i    (c2c_rx_tx_timestamp_i),
      .c2c_rx_dst_chip_i        (pcs_rx_dst_chip),
      .c2c_rx_crc8_i            (c2c_rx_crc8_i),
      .c2c_tx_valid_o           (tx_v_sl),
      .c2c_tx_data_o            (tx_d_sl),
      .c2c_tx_timestamp_o       (tx_ts_sl),
      .c2c_tx_dst_chip_o        (tx_dst_sl),
      .c2c_tx_crc8_o            (tx_crc_sl),
      .c2c_tx_port_sel_o        (tx_port_sl),
      .collision_fault_o        (coll_fault_unused),
      .collision_sticky_o       (sl_collision_sticky[sl]),
      .barrier_waiting_o        (barrier_wait_unused),
      .barrier_release_pulse_o  (bar_rel_unused),
      .barrier_release_cnt_o    (bar_cnt_unused),
      .realsync_aligned_time_o  (rs_time_sl),
      .realsync_drift_fault_o   (sl_realsync_drift[sl]),
      .deskew_release_valid_o   (dsk_rel_unused),
      .measured_skew_o          (skew_unused),
      .c2c_crc_err_o            (sl_nim_crc_err[sl]),
      .ecc_single_err_o         (sl_ecc_sec[sl]),
      .ecc_double_err_o         (sl_ecc_ded[sl]),
      .bank_conflict_err_o      (sl_bank_conflict[sl]),
      .gated_hop_count_o        (gated_hop_unused),
      .zero_skip_count_w_o      (sl_zero_skip_w[sl]),
      .zero_skip_count_e_o      (sl_zero_skip_e[sl]),
      .mul_gate_active_o        (mul_gate_unused),
      .lut_gate_active_o        (lut_gate_unused),
      .vxm_reduce_sum_o         (vxm_sum_sl),
      .vxm_reduce_max_o         (vxm_max_sl),
      .mem_mbist_en_i           (csr_mbist_en),
      .mem_sleep_n_i            (csr_mem_sleep_n),
      .bank_repair_en_w_i       (csr_repair_en_w),
      .bank_repair_addr_w_i     (csr_repair_addr_w),
      .bank_repair_en_e_i       (csr_repair_en_e),
      .bank_repair_addr_e_i     (csr_repair_addr_e),
      .mem_mbist_done_o         (sl_mbist_done[sl]),
      .mem_mbist_fail_o         (sl_mbist_fail[sl])
    );

    if (sl == 0) begin : gen_sl0_primary
      assign sl0_pc_slice          = pc_sl;
      assign sl0_pc_row            = pc_row_sl;
      assign sl0_realsync_time     = rs_time_sl;
      assign nim_tx_valid          = tx_v_sl;
      assign nim_tx_data           = tx_d_sl;
      assign nim_tx_timestamp      = tx_ts_sl;
      assign nim_tx_dst_chip       = tx_dst_sl;
      assign nim_tx_crc8           = tx_crc_sl;
      assign nim_tx_port_sel       = tx_port_sl;
      assign sl0_vxm_reduce_sum    = vxm_sum_sl;
      assign sl0_vxm_reduce_max    = vxm_max_sl;
      assign sl0_stream_valid_east = ev_sl;
      assign sl0_stream_data_east  = ed_sl;
      assign sl0_stream_valid_west = wv_sl;
      assign sl0_stream_data_west  = wd_sl;
      wire _unused_sl0 = &{1'b0, vliw_bndl_sl, fetch_en_unused, barrier_wait_unused, coll_fault_unused,
                           bar_rel_unused, dsk_rel_unused, mul_gate_unused, lut_gate_unused,
                           bar_cnt_unused, gated_hop_unused, skew_unused};
    end else begin : gen_sl_secondary_unused
      wire _unused_slk = &{1'b0, pc_sl, pc_row_sl, vliw_bndl_sl, rs_time_sl, tx_v_sl, tx_d_sl, tx_ts_sl,
                           tx_dst_sl, tx_crc_sl, tx_port_sl, vxm_sum_sl, vxm_max_sl,
                           ev_sl, ed_sl, wv_sl, wd_sl, fetch_en_unused, barrier_wait_unused,
                           coll_fault_unused, bar_rel_unused, dsk_rel_unused, mul_gate_unused,
                           lut_gate_unused, bar_cnt_unused, gated_hop_unused, skew_unused};
    end
  end

  // Aggregate status across all Superlanes
  logic [groq_pkg::NUM_SLICES-1:0] agg_halted;
  logic [groq_pkg::NUM_SLICES-1:0] agg_active;
  logic [5:0] min_zero_skip;
  logic [1:0] agg_ecc_sec, agg_ecc_ded, agg_bank_conf;
  always_comb begin
    agg_halted    = {groq_pkg::NUM_SLICES{1'b1}};
    agg_active    = '0;
    min_zero_skip = '1;
    agg_ecc_sec   = 2'b00;
    agg_ecc_ded   = 2'b00;
    agg_bank_conf = 2'b00;
    for (int i = 0; i < P_NUM_SUPERLANES; i++) begin
      // The droop model is normalized to one lane. Do not discount demand
      // for skipped multiplies unless every lane skipped at least that many.
      logic [5:0] skips;
      skips = {1'b0, sl_zero_skip_w[i]} + {1'b0, sl_zero_skip_e[i]};
      if (skips < min_zero_skip) min_zero_skip = skips;
      agg_active    = agg_active | (sl_vliw_valid[i] & ~sl_halted[i]);
      agg_halted    = agg_halted & sl_halted[i];
      agg_ecc_sec   = agg_ecc_sec | sl_ecc_sec[i];
      agg_ecc_ded   = agg_ecc_ded | sl_ecc_ded[i];
      agg_bank_conf = agg_bank_conf | sl_bank_conflict[i];
    end
  end
  assign slice_halted_o = agg_halted;

  // ---------------------------------------------------------------------------
  // 6. Pipelined Cross-Die L*di/dt Power Droop & Thermal Controller
  //    (Breaks the 1.52mm MXM -> Droop -> emerg_throttle_o combinational path)
  // ---------------------------------------------------------------------------
  logic [7:0]  live_slice_active_q;
  logic [5:0]  live_zero_skip_q;
  logic [7:0]  droop_raw_unused, droop_bleed_curr_unused;
  logic signed [8:0] droop_didt_unused;
  logic [7:0]  droop_eff_current_c, droop_bleed_mask_c, droop_thermal_temp_c_c;
  logic [11:0] droop_vdd_est_mv_c;
  logic        droop_emerg_throttle_c;
  logic [15:0] droop_mitigated_events;

  logic [7:0]  droop_eff_curr_q, droop_bleed_mask_q, droop_temp_q;
  logic [11:0] droop_vdd_est_q;
  logic        emerg_throttle_q;

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      live_slice_active_q <= 8'd0;
      live_zero_skip_q    <= 6'd0;
      droop_eff_curr_q    <= 8'd0;
      droop_bleed_mask_q  <= 8'd0;
      droop_vdd_est_q     <= 12'd850;
      droop_temp_q        <= 8'd45;
      emerg_throttle_q    <= 1'b0;
    end else begin
      live_slice_active_q <= agg_active;
      live_zero_skip_q    <= min_zero_skip;
      droop_eff_curr_q    <= droop_eff_current_c;
      droop_bleed_mask_q  <= droop_bleed_mask_c;
      droop_vdd_est_q     <= droop_vdd_est_mv_c;
      droop_temp_q        <= droop_thermal_temp_c_c;
      emerg_throttle_q    <= droop_emerg_throttle_c;
    end
  end

  groq_power_droop_controller u_power_droop (
    .clk                      (clk),
    .rst_n                    (core_rst_n),
    .enable_i                 (csr_droop_en),
    .slice_active_i           (live_slice_active_q),
    .mxm_zero_skip_cnt_i      (live_zero_skip_q),
    .prewarm_hint_i           (csr_droop_prewarm_hint),
    .prewarm_target_level_i   (csr_droop_prewarm_tgt),
    .max_didt_step_i          (csr_droop_max_didt),
    .vdd_nominal_mv_i         (csr_droop_vdd_nom),
    .droop_emerg_thresh_mv_i  (csr_droop_emerg_thresh),
    .raw_demand_o             (droop_raw_unused),
    .eff_current_o            (droop_eff_current_c),
    .dummy_bleed_current_o    (droop_bleed_curr_unused),
    .dummy_bleed_mask_o       (droop_bleed_mask_c),
    .didt_signed_o            (droop_didt_unused),
    .vdd_est_mv_o             (droop_vdd_est_mv_c),
    .thermal_temp_c_o         (droop_thermal_temp_c_c),
    .emerg_throttle_o         (droop_emerg_throttle_c),
    .droop_mitigated_events_o (droop_mitigated_events)
  );

  assign droop_bleed_mask_o = droop_bleed_mask_q;
  assign emerg_throttle_o   = emerg_throttle_q;

  // ---------------------------------------------------------------------------
  // 7. Dragonfly 64B/66B C2C SerDes PCS + Go-Back-N Replay Engine
  // ---------------------------------------------------------------------------
  logic         pcs_tx_ready_unused;
  logic [1:0]   pcs_sync_hdr_unused;
  logic [3:0]   pcs_tx_seq_unused, pcs_rx_seq_unused;
  logic [15:0]  pcs_crc16_unused, pcs_meta_unused;
  logic [127:0] pcs_scram_unused;
  logic [3:0]   pcs_rx_hop_unused, pcs_rx_op_unused;
  logic [2:0]   pcs_link_state_unused;
  logic signed [7:0] pcs_skew_unused;

  groq_c2c_serdes_pcs u_c2c_pcs (
    .clk                    (clk),
    .rst_n                  (core_rst_n),
    .link_enable_i          (csr_c2c_link_en),
    .scramble_en_i          (csr_c2c_scramble_en),
    .rx_ts1_seen_i          (c2c_rx_ts1_seen_i),
    .rx_ts2_seen_i          (c2c_rx_ts2_seen_i),
    .deskew_done_i          (c2c_deskew_done_i),
    .retrain_req_i          (c2c_retrain_req_i),
    .local_realsync_cnt_i   (sl0_realsync_time[7:0]),
    .rx_beacon_ts_i         (c2c_rx_tx_timestamp_i[7:0]),
    .tx_flit_valid_i        (nim_tx_valid),
    .tx_flit_data_i         (nim_tx_data),
    .tx_dst_chip_i          (nim_tx_dst_chip),
    .tx_hop_cnt_i           ({2'b00, nim_tx_port_sel}),
    .tx_opcode_i            (nim_tx_crc8[3:0]),
    .tx_ready_o             (pcs_tx_ready_unused),
    .nack_req_i             (c2c_nack_req_i),
    .nack_seq_i             (c2c_nack_seq_i),
    .phy_tx_valid_o         (phy_tx_valid_o),
    .phy_tx_frame_o         (phy_tx_frame_o),
    .tx_sync_hdr_o          (pcs_sync_hdr_unused),
    .tx_crc16_o             (pcs_crc16_unused),
    .tx_meta_o              (pcs_meta_unused),
    .tx_scrambled_payload_o (pcs_scram_unused),
    .replay_active_o        (c2c_replay_active_o),
    .tx_seq_num_o           (pcs_tx_seq_unused),
    .phy_rx_valid_i         (phy_rx_valid_i),
    .phy_rx_frame_i         (phy_rx_frame_i),
    .rx_flit_valid_o        (pcs_rx_valid),
    .rx_flit_data_o         (pcs_rx_data),
    .rx_dst_chip_o          (pcs_rx_dst_chip),
    .rx_hop_cnt_o           (pcs_rx_hop_unused),
    .rx_opcode_o            (pcs_rx_op_unused),
    .rx_seq_num_o           (pcs_rx_seq_unused),
    .rx_crc16_err_o         (pcs_rx_crc16_err),
    .rx_sync_err_o          (pcs_rx_sync_err),
    .nack_req_o             (c2c_nack_req_o),
    .nack_seq_o             (c2c_nack_seq_o),
    .link_state_o           (pcs_link_state_unused),
    .link_up_o              (c2c_link_up_o),
    .measured_skew_o        (pcs_skew_unused)
  );

  // ---------------------------------------------------------------------------
  // 8. Standard APB3 Host CSR Controller (Always-On Reset Domain: aon_rst_n)
  // ---------------------------------------------------------------------------
  wire dma_overlap_beat = (csr_icu_enable && !(&agg_halted)) &&
                          (dma_mem_w_wr_en || dma_mem_e_wr_en || kv_w_wr_fire || kv_e_wr_fire);

  groq_csr_ctrl #(
    .P_NUM_SUPERLANES (P_NUM_SUPERLANES),
    .P_MEM_BANKS      (P_MEM_BANKS),
    .P_MEM_ADDR_W     (P_MEM_ADDR_W)
  ) u_csr (
    .clk                      (clk),
    .rst_n                    (aon_rst_n),
    .psel_i                   (csr_psel_i),
    .penable_i                (csr_penable_i),
    .pwrite_i                 (csr_pwrite_i),
    .paddr_i                  (csr_paddr_i),
    .pwdata_i                 (csr_pwdata_i),
    .prdata_o                 (csr_prdata_o),
    .pready_o                 (csr_pready_o),
    .pslverr_o                (csr_pslverr_o),
    .irq_o                    (irq_o),
    .soft_rst_o               (csr_soft_rst),
    .icu_enable_o             (csr_icu_enable),
    .icu_dispatch_o           (csr_icu_dispatch),
    .local_chip_id_o          (csr_local_chip_id),
    .c2c_link_enable_o        (csr_c2c_link_en),
    .c2c_scramble_en_o        (csr_c2c_scramble_en),
    .droop_enable_o           (csr_droop_en),
    .mbist_en_o               (csr_mbist_en),
    .mem_err_inject_en_o      (csr_mem_err_inj_en),
    .mem_sleep_n_o            (csr_mem_sleep_n),
    .expected_flight_cycles_o (csr_exp_flight_cyc),
    .realsync_ext_adj_en_o    (csr_realsync_adj_en),
    .realsync_ext_adj_val_o   (csr_realsync_adj_val),
    .droop_max_didt_step_o    (csr_droop_max_didt),
    .droop_prewarm_target_o   (csr_droop_prewarm_tgt),
    .droop_prewarm_hint_o     (csr_droop_prewarm_hint),
    .droop_vdd_nominal_mv_o   (csr_droop_vdd_nom),
    .droop_emerg_thresh_mv_o  (csr_droop_emerg_thresh),
    .bank_repair_en_w_o       (csr_repair_en_w),
    .bank_repair_addr_w_o     (csr_repair_addr_w),
    .bank_repair_en_e_o       (csr_repair_en_e),
    .bank_repair_addr_e_o     (csr_repair_addr_e),
    .mem_err_inject_mask_o    (csr_mem_err_inj_mask),
    .obs_slice_sel_o          (csr_obs_slice_sel),
    .obs_stream_sel_o         (csr_obs_stream_sel),
    .wdt_fault_o              (csr_wdt_fault),
    .dma_overlap_en_o         (csr_dma_overlap_en),
    .kv_fwht_en_o             (csr_kv_fwht_en),
    .kv_quant_mode_o          (csr_kv_quant_mode),
    .kv_mxint8_en_o           (csr_kv_mxint8_en),
    .kv_autopromote_en_o      (csr_kv_autopromote_en),
    .kv_sram_hemi_o           (csr_kv_sram_hemi),
    .kv_outlier_exp_thresh_o  (csr_kv_outlier_thresh),
    .dot_mode_o               (csr_dot_mode),
    .dot_zero_skip_en_o       (csr_dot_zero_skip_en),
    .spec_op_mode_o           (csr_spec_op_mode),
    .spec_top_k_o             (csr_spec_top_k),
    .spec_inv_temp_o          (csr_spec_inv_temp),
    .spec_top_p_thresh_o      (csr_spec_top_p_thresh),
    .spec_rng_thresh_o        (csr_spec_rng_thresh),
    .sram_scrub_en_o          (csr_sram_scrub_en),
    .slice_halted_i           (agg_halted),
    .c2c_link_up_i            (c2c_link_up_o),
    .c2c_replay_active_i      (c2c_replay_active_o),
    .dma_busy_i               (dma_busy),
    .dma_window_stall_i       (dma_window_stall),
    .dma_overlap_beat_i       (dma_overlap_beat),
    .dma_done_irq_i           (dma_done_irq),
    .dma_parity_err_i         (dma_parity_err),
    .dma_completed_desc_cnt_i (dma_completed_desc_cnt),
    .dma_beats_transferred_i  (dma_beats_transferred),
    .mbist_done_i             (&sl_mbist_done),
    .mbist_fail_i             (|sl_mbist_fail),
    .droop_emerg_throttle_i   (emerg_throttle_q),
    .droop_vdd_est_mv_i       (droop_vdd_est_q),
    .droop_eff_current_i      (droop_eff_curr_q),
    .droop_thermal_temp_c_i   (droop_temp_q),
    .droop_dummy_bleed_mask_i (droop_bleed_mask_q),
    .droop_mitigated_events_i (droop_mitigated_events),
    .ecc_single_err_i         (agg_ecc_sec),
    .ecc_double_err_i         (agg_ecc_ded),
    .bank_conflict_err_i      (agg_bank_conf),
    .collision_sticky_i       (|sl_collision_sticky),
    .realsync_drift_fault_i   (|sl_realsync_drift),
    .nim_crc_err_i            (|sl_nim_crc_err),
    .pcs_crc16_err_i          (pcs_rx_crc16_err),
    .pcs_sync_err_i           (pcs_rx_sync_err),
    .imem_oob_fault_i         (imem_oob_fault),
    .vxm_reduce_sum_i         (sl0_vxm_reduce_sum),
    .vxm_reduce_max_i         (sl0_vxm_reduce_max),
    .zero_skip_count_w_i      (sl_zero_skip_w[0]),
    .zero_skip_count_e_i      (sl_zero_skip_e[0]),
    .kv_out_valid_i           (kv_q_valid),
    .kv_out_scale_i           (kv_q_scale),
    .kv_out_autoprom_i        (kv_q_autoprom),
    .kv_fwht_nan_bypass_i     (kv_fwht_nan_bypass),
    .dot_out_valid_i          (lpx_dot_valid),
    .dot_out_fp32_i           (lpx_dot_fp32),
    .spec_out_valid_i         (lpx_spec_valid),
    .spec_total_emitted_i     (lpx_spec_total_emit),
    .spec_committed_toks_i    (lpx_spec_comm_toks),
    .spec_kv_advance_i        (lpx_spec_kv_adv),
    .cdc_fifo_full_i          (cdc_fifo_full),
    .cdc_fifo_empty_i         (cdc_fifo_empty)
  );

  // ---------------------------------------------------------------------------
  // 9. Registered Stream Fabric Observability & Fault Pin Aggregation
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      obs_east_valid_o <= 1'b0;
      obs_east_data_o  <= '0;
      obs_west_valid_o <= 1'b0;
      obs_west_data_o  <= '0;
      fault_flags_o    <= '0;
    end else begin
      obs_east_valid_o <= sl0_stream_valid_east[csr_obs_slice_sel][csr_obs_stream_sel];
      obs_east_data_o  <= sl0_stream_data_east[csr_obs_slice_sel][csr_obs_stream_sel];
      obs_west_valid_o <= sl0_stream_valid_west[csr_obs_slice_sel][csr_obs_stream_sel];
      obs_west_data_o  <= sl0_stream_data_west[csr_obs_slice_sel][csr_obs_stream_sel];
      fault_flags_o    <= {
        csr_wdt_fault,
        (|sl_mbist_fail),
        imem_oob_fault,
        emerg_throttle_q,
        dma_parity_err,
        pcs_rx_sync_err,
        pcs_rx_crc16_err,
        (|sl_nim_crc_err),
        (|sl_realsync_drift),
        (|sl_collision_sticky),
        (|agg_bank_conf),
        (|agg_ecc_ded),
        (|agg_ecc_sec)
      };
    end
  end

  wire _unused_chip = &{1'b0,
    nim_tx_timestamp, nim_tx_crc8[7:4], sl0_realsync_time[63:8], dma_imem_wr_addr,
    dma_superlane_mask_i, csr_sram_scrub_en,
    axis_pkts_rx_unused, axis_beats_rx_unused,
    dma_full_unused, dma_empty_unused, dma_head_unused, dma_tail_unused, dma_cnt_unused,
    droop_raw_unused, droop_bleed_curr_unused, droop_didt_unused,
    pcs_tx_ready_unused, pcs_sync_hdr_unused, pcs_tx_seq_unused, pcs_rx_seq_unused,
    pcs_crc16_unused, pcs_meta_unused, pcs_scram_unused, pcs_rx_hop_unused,
    pcs_rx_op_unused, pcs_link_state_unused, pcs_skew_unused};

endmodule : groq_lpu_chip_top

`endif // GROQ_LPU_CHIP_TOP_SV
