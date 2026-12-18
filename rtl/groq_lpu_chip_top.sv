// =============================================================================
// File: rtl/groq_lpu_chip_top.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Commercial-Grade Single-Chip Tapeout Top-Level Wrapper.
//              Unifies ALL production silicon subsystems into one coherent die:
//                1) Standard APB3 32-Bit Host MMIO Control Plane (groq_csr_ctrl)
//                   with Chip ID, Soft-Reset domain, RW1C Faults, IRQ, Telemetry
//                2) Scatter-Gather Host PCIe/C2C DMA Engine (groq_pcie_c2c_dma)
//                   with Zero-VLIW-Contention admission & byte parity check
//                3) Deterministic L*di/dt Power Droop & Thermal Controller
//                   (groq_power_droop_controller) wired to live slice activity
//                4) Scalable Multi-Superlane 8-Slice Groq LPU Core Array
//                   (P_NUM_SUPERLANES x groq_lpu_top, optional 2-stage VXM)
//                5) Shared On-Chip 8-Slice 144-Bit VLIW IMEM (groq_lpu_imem)
//                   with OOB fetch protection
//                6) Dragonfly 64B/66B C2C SerDes PCS + Go-Back-N Replay Engine
//                   (groq_c2c_serdes_pcs)
//                7) Full MBIST, eFuse Row-Repair, Sleep Gating & ECC RAS wiring
// =============================================================================
`ifndef GROQ_LPU_CHIP_TOP_SV
`define GROQ_LPU_CHIP_TOP_SV

`include "groq_pkg.sv"

module groq_lpu_chip_top #(
  parameter int unsigned P_NUM_SUPERLANES  = 1,
  parameter int unsigned P_MEM_BANKS       = 4,
  parameter int unsigned P_MEM_BANK_ID_W   = 2,
  parameter int unsigned P_MEM_ADDR_W      = 3,
  parameter int unsigned P_IMEM_DEPTH      = 8,
  parameter int unsigned P_IMEM_ADDR_W     = (P_IMEM_DEPTH > 1) ? $clog2(P_IMEM_DEPTH) : 1,
  parameter bit          P_MXM_ENABLE_FP8  = 1'b0,
  parameter bit          P_MXM_ENABLE_FP16 = 1'b0,
  parameter bit          P_VXM_PIPE_STAGE  = 1'b1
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
  // 2. Host PCIe Gen5 / NVLink-C2C Scatter-Gather DMA Ingress Port
  // ---------------------------------------------------------------------------
  input  logic                                     dma_desc_push_valid_i,
  input  logic [127:0]                             dma_desc_push_data_i,
  output logic                                     dma_desc_push_ready_o,
  input  logic                                     dma_payload_valid_i,
  input  logic [groq_pkg::STREAM_WIDTH-1:0]        dma_payload_data_i,
  input  logic [15:0]                              dma_payload_parity_i,
  output logic                                     dma_payload_ready_o,
  input  logic [7:0]                               dma_superlane_mask_i,

  // ---------------------------------------------------------------------------
  // 3. Dragonfly Chip-to-Chip (C2C) 64B/66B SerDes Physical Link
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
  // 4. Stream Fabric Observability & Hardware Telemetry Pins
  // ---------------------------------------------------------------------------
  output logic                                     obs_east_valid_o,
  output logic [groq_pkg::STREAM_WIDTH-1:0]        obs_east_data_o,
  output logic                                     obs_west_valid_o,
  output logic [groq_pkg::STREAM_WIDTH-1:0]        obs_west_data_o,
  output logic [groq_pkg::NUM_SLICES-1:0]          slice_halted_o,
  output logic [11:0]                              fault_flags_o,
  output logic [7:0]                               droop_bleed_mask_o,
  output logic                                     emerg_throttle_o
);

  // ---------------------------------------------------------------------------
  // 1. CSR Control Signals & Glitch-Free DFT-Friendly Core Soft-Reset Domain
  // ---------------------------------------------------------------------------
  logic                          csr_soft_rst;
  logic                          csr_icu_enable;
  logic [3:0]                    csr_local_chip_id;
  logic                          csr_c2c_link_en;
  logic                          csr_c2c_scramble_en;
  logic                          csr_droop_en;
  logic                          csr_mbist_en;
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

  // DFT-bypassed soft reset: resets compute/DMA/IMEM/PCS without wiping CSR fault logs
  wire core_rst_n = scan_mode_i ? rst_n : (rst_n & ~csr_soft_rst);

  // ---------------------------------------------------------------------------
  // 2. Shared On-Chip 8-Slice 144-Bit VLIW IMEM + PCIe/C2C Scatter-Gather DMA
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

  always_ff @(posedge clk or negedge core_rst_n) begin
    if (!core_rst_n) chip_cycle_lo_q <= 16'd0;
    else             chip_cycle_lo_q <= chip_cycle_lo_q + 16'd1;
  end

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
    .vliw_active_window_i (csr_icu_enable && !(&slice_halted_o)),
    .vliw_sram_busy_i     (csr_mbist_en),
    .vliw_sram_w_busy_i   (1'b0),
    .vliw_sram_e_busy_i   (1'b0),
    .desc_push_valid_i    (dma_desc_push_valid_i),
    .desc_push_data_i     (dma_desc_push_data_i),
    .desc_push_ready_o    (dma_desc_push_ready_o),
    .full_o               (),
    .empty_o              (),
    .head_ptr_o           (),
    .tail_ptr_o           (),
    .desc_count_o         (),
    .dma_payload_valid_i  (dma_payload_valid_i),
    .dma_payload_data_i   (dma_payload_data_i),
    .dma_payload_parity_i (dma_payload_parity_i),
    .dma_payload_ready_o  (dma_payload_ready_o),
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

  logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::VLIW_INSTR_BITS-1:0] imem_bundle;
  logic [groq_pkg::NUM_SLICES-1:0][15:0] sl0_pc_slice;
  logic [groq_pkg::NUM_SLICES-1:0]       imem_pc_oob;
  wire imem_oob_fault = |imem_pc_oob;

  groq_lpu_imem #(
    .P_NUM_SLICES (groq_pkg::NUM_SLICES),
    .P_DEPTH      (P_IMEM_DEPTH),
    .P_ADDR_W     (P_IMEM_ADDR_W)
  ) u_imem (
    .clk        (clk),
    .rst_n      (core_rst_n),
    .wr_en_i    (dma_imem_wr_en),
    .wr_slice_i (dma_imem_wr_slice),
    .wr_addr_i  (dma_imem_wr_addr[P_IMEM_ADDR_W-1:0]),
    .wr_data_i  (dma_imem_wr_data),
    .pc_slice_i (sl0_pc_slice),
    .bundle_o   (imem_bundle),
    .pc_oob_o   (imem_pc_oob)
  );

  // ---------------------------------------------------------------------------
  // 3. Scalable Multi-Superlane 8-Slice Groq LPU Array (Lockstep SIMD/VLIW)
  // ---------------------------------------------------------------------------
  logic [P_NUM_SUPERLANES-1:0][groq_pkg::NUM_SLICES-1:0]       sl_halted;
  logic [P_NUM_SUPERLANES-1:0][groq_pkg::NUM_SLICES-1:0]       sl_vliw_valid;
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

  wire effective_icu_en = csr_icu_enable && !dma_busy && !csr_mbist_en;

  for (genvar sl = 0; sl < P_NUM_SUPERLANES; sl++) begin : gen_superlane
    logic [groq_pkg::NUM_SLICES-1:0][15:0] pc_sl;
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

    groq_lpu_top #(
      .P_MEM_BANKS       (P_MEM_BANKS),
      .P_MEM_BANK_ID_W   (P_MEM_BANK_ID_W),
      .P_MEM_ADDR_W      (P_MEM_ADDR_W),
      .P_SNAPSHOT        (1'b0),
      .P_MXM_ENABLE_FP8  (P_MXM_ENABLE_FP8),
      .P_MXM_ENABLE_FP16 (P_MXM_ENABLE_FP16),
      .P_VXM_PIPE_STAGE  (P_VXM_PIPE_STAGE)
    ) u_lpu_core (
      .clk                      (clk),
      .rst_n                    (core_rst_n),
      .icu_enable_i             (effective_icu_en),
      .imem_vliw_bundle_i       (imem_bundle),
      .imem_fetch_en_o          (),
      .pc_slice_o               (pc_sl),
      .slice_vliw_valid_o       (sl_vliw_valid[sl]),
      .slice_vliw_bundle_o      (),
      .slice_halted_o           (sl_halted[sl]),
      .ext_east_inject_en_i     ('0),
      .ext_east_inject_data_i   ('0),
      .ext_west_inject_en_i     ('0),
      .ext_west_inject_data_i   ('0),
      .ext_overwrite_allow_i    (1'b0),
      .stream_valid_east_o      (ev_sl),
      .stream_data_east_o       (ed_sl),
      .stream_valid_west_o      (wv_sl),
      .stream_data_west_o       (wd_sl),
      .host_mem_w_wr_en_i       (dma_mem_w_wr_en && sl_dma_sel),
      .host_mem_w_bank_i        (dma_mem_w_bank),
      .host_mem_w_addr_i        (dma_mem_w_addr),
      .host_mem_w_data_i        (dma_mem_w_data),
      .host_mem_e_wr_en_i       (dma_mem_e_wr_en && sl_dma_sel),
      .host_mem_e_bank_i        (dma_mem_e_bank),
      .host_mem_e_addr_i        (dma_mem_e_addr),
      .host_mem_e_data_i        (dma_mem_e_data),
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
      .collision_fault_o        (),
      .collision_sticky_o       (sl_collision_sticky[sl]),
      .barrier_waiting_o        (),
      .barrier_release_pulse_o  (),
      .barrier_release_cnt_o    (),
      .realsync_aligned_time_o  (rs_time_sl),
      .realsync_drift_fault_o   (sl_realsync_drift[sl]),
      .deskew_release_valid_o   (),
      .measured_skew_o          (),
      .c2c_crc_err_o            (sl_nim_crc_err[sl]),
      .ecc_single_err_o         (sl_ecc_sec[sl]),
      .ecc_double_err_o         (sl_ecc_ded[sl]),
      .bank_conflict_err_o      (sl_bank_conflict[sl]),
      .gated_hop_count_o        (),
      .zero_skip_count_w_o      (sl_zero_skip_w[sl]),
      .zero_skip_count_e_o      (sl_zero_skip_e[sl]),
      .mul_gate_active_o        (),
      .lut_gate_active_o        (),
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
    end
  end

  // Aggregate status across all Superlanes
  logic [groq_pkg::NUM_SLICES-1:0] agg_halted;
  logic [1:0] agg_ecc_sec, agg_ecc_ded, agg_bank_conf;
  always_comb begin
    agg_halted    = {groq_pkg::NUM_SLICES{1'b1}};
    agg_ecc_sec   = 2'b00;
    agg_ecc_ded   = 2'b00;
    agg_bank_conf = 2'b00;
    for (int i = 0; i < P_NUM_SUPERLANES; i++) begin
      agg_halted    = agg_halted & sl_halted[i];
      agg_ecc_sec   = agg_ecc_sec | sl_ecc_sec[i];
      agg_ecc_ded   = agg_ecc_ded | sl_ecc_ded[i];
      agg_bank_conf = agg_bank_conf | sl_bank_conflict[i];
    end
  end
  assign slice_halted_o = agg_halted;

  // ---------------------------------------------------------------------------
  // 4. Deterministic L*di/dt Power Droop & Thermal Controller
  // ---------------------------------------------------------------------------
  logic [7:0]  droop_eff_current;
  logic [11:0] droop_vdd_est_mv;
  logic [7:0]  droop_thermal_temp_c;
  logic [15:0] droop_mitigated_events;
  wire [7:0]   live_slice_active = sl_vliw_valid[0] & ~sl_halted[0];
  wire [5:0]   live_zero_skip    = {1'b0, sl_zero_skip_w[0]} + {1'b0, sl_zero_skip_e[0]};

  groq_power_droop_controller u_power_droop (
    .clk                      (clk),
    .rst_n                    (core_rst_n),
    .enable_i                 (csr_droop_en),
    .slice_active_i           (live_slice_active),
    .mxm_zero_skip_cnt_i      (live_zero_skip),
    .prewarm_hint_i           (csr_droop_prewarm_hint),
    .prewarm_target_level_i   (csr_droop_prewarm_tgt),
    .max_didt_step_i          (csr_droop_max_didt),
    .vdd_nominal_mv_i         (csr_droop_vdd_nom),
    .droop_emerg_thresh_mv_i  (csr_droop_emerg_thresh),
    .raw_demand_o             (),
    .eff_current_o            (droop_eff_current),
    .dummy_bleed_current_o    (),
    .dummy_bleed_mask_o       (droop_bleed_mask_o),
    .didt_signed_o            (),
    .vdd_est_mv_o             (droop_vdd_est_mv),
    .thermal_temp_c_o         (droop_thermal_temp_c),
    .emerg_throttle_o         (emerg_throttle_o),
    .droop_mitigated_events_o (droop_mitigated_events)
  );

  // ---------------------------------------------------------------------------
  // 5. Dragonfly 64B/66B C2C SerDes PCS + Go-Back-N Replay Engine
  // ---------------------------------------------------------------------------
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
    .tx_ready_o             (),
    .nack_req_i             (c2c_nack_req_i),
    .nack_seq_i             (c2c_nack_seq_i),
    .phy_tx_valid_o         (phy_tx_valid_o),
    .phy_tx_frame_o         (phy_tx_frame_o),
    .tx_sync_hdr_o          (),
    .tx_crc16_o             (),
    .tx_meta_o              (),
    .tx_scrambled_payload_o (),
    .replay_active_o        (c2c_replay_active_o),
    .tx_seq_num_o           (),
    .phy_rx_valid_i         (phy_rx_valid_i),
    .phy_rx_frame_i         (phy_rx_frame_i),
    .rx_flit_valid_o        (pcs_rx_valid),
    .rx_flit_data_o         (pcs_rx_data),
    .rx_dst_chip_o          (pcs_rx_dst_chip),
    .rx_hop_cnt_o           (),
    .rx_opcode_o            (),
    .rx_seq_num_o           (),
    .rx_crc16_err_o         (pcs_rx_crc16_err),
    .rx_sync_err_o          (pcs_rx_sync_err),
    .nack_req_o             (c2c_nack_req_o),
    .nack_seq_o             (c2c_nack_seq_o),
    .link_state_o           (),
    .link_up_o              (c2c_link_up_o),
    .measured_skew_o        ()
  );

  // ---------------------------------------------------------------------------
  // 6. Standard APB3 Host CSR Controller (Always-On Reset Domain: rst_n)
  // ---------------------------------------------------------------------------
  groq_csr_ctrl #(
    .P_NUM_SUPERLANES (P_NUM_SUPERLANES),
    .P_MEM_BANKS      (P_MEM_BANKS),
    .P_MEM_ADDR_W     (P_MEM_ADDR_W)
  ) u_csr (
    .clk                      (clk),
    .rst_n                    (rst_n),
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
    .slice_halted_i           (agg_halted),
    .c2c_link_up_i            (c2c_link_up_o),
    .c2c_replay_active_i      (c2c_replay_active_o),
    .dma_busy_i               (dma_busy),
    .dma_done_irq_i           (dma_done_irq),
    .dma_parity_err_i         (dma_parity_err),
    .dma_completed_desc_cnt_i (dma_completed_desc_cnt),
    .dma_beats_transferred_i  (dma_beats_transferred),
    .mbist_done_i             (&sl_mbist_done),
    .mbist_fail_i             (|sl_mbist_fail),
    .droop_emerg_throttle_i   (emerg_throttle_o),
    .droop_vdd_est_mv_i       (droop_vdd_est_mv),
    .droop_eff_current_i      (droop_eff_current),
    .droop_thermal_temp_c_i   (droop_thermal_temp_c),
    .droop_dummy_bleed_mask_i (droop_bleed_mask_o),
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
    .zero_skip_count_e_i      (sl_zero_skip_e[0])
  );

  // ---------------------------------------------------------------------------
  // 7. Registered Stream Fabric Observability & Fault Pin Aggregation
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
        (|sl_mbist_fail),
        imem_oob_fault,
        emerg_throttle_o,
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

  wire _unused_chip = &{1'b0, dma_window_stall, nim_tx_timestamp, dma_superlane_mask_i};

endmodule : groq_lpu_chip_top

`endif // GROQ_LPU_CHIP_TOP_SV
