// =============================================================================
// File: rtl/groq_programmable_cluster.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Programmable 8-Chip Dragonfly Groq LPU Cluster with real
//              per-chip, per-slice addressable Instruction Memory (IMEM),
//              Host/DMA SRAM preload, hardware RealSync/PCS/ECC fault latching,
//              and cycle-accurate execution of compiled 144-bit VLIW programs.
// =============================================================================
`ifndef GROQ_PROGRAMMABLE_CLUSTER_SV
`define GROQ_PROGRAMMABLE_CLUSTER_SV

`include "groq_pkg.sv"

module groq_programmable_cluster #(
  parameter int P_NUM_CHIPS  = 8,
  parameter int P_IMEM_DEPTH = 512,
  parameter int P_IMEM_AW    = (P_IMEM_DEPTH > 1) ? $clog2(P_IMEM_DEPTH) : 1,
  parameter bit P_SNAPSHOT   = 1,
  parameter bit P_LOCAL_FILL = 1,
  parameter bit P_MXM_INT8_ONLY = 0
) (
  input  logic                                       clk,
  input  logic                                       rst_n,

  // Execution Control
  input  logic                                       run_enable_i,
  input  logic [P_NUM_CHIPS-1:0]                     chip_mask_i,
  output logic                                       all_halted_o,
  output logic [P_NUM_CHIPS-1:0]                     pcs_link_up_o,
  output logic [15:0]                                exec_cycles_o,

  // Per-Chip / Per-Slice IMEM Load Interface (active when !run_enable_i)
  input  logic                                       imem_wr_en_i,
  input  logic [2:0]                                 imem_wr_chip_i,
  input  logic                                       imem_wr_bcast_i,
  input  logic [2:0]                                 imem_wr_slice_i,
  input  logic [P_IMEM_AW-1:0]                       imem_wr_addr_i,
  input  logic [groq_pkg::VLIW_INSTR_BITS-1:0]       imem_wr_data_i,

  // Cluster Host DMA SRAM Preload Interface (West & East SRAM, Banks 0..3)
  input  logic [2:0]                                 dma_target_chip_i,
  input  logic                                       dma_bcast_all_chips_i,
  input  logic                                       dma_desc_push_valid_i,
  input  logic [127:0]                               dma_desc_push_data_i,
  output logic                                       dma_desc_push_ready_o,
  input  logic                                       dma_payload_valid_i,
  input  logic [groq_pkg::STREAM_WIDTH-1:0]          dma_payload_data_i,
  input  logic [15:0]                                dma_payload_parity_i,
  output logic                                       dma_payload_ready_o,
  output logic                                       dma_busy_o,
  output logic                                       dma_done_irq_o,

  // Fast Parallel Local West SRAM Fill Port (optional bypass while idle)
  input  logic                                       local_write_i,
  output logic                                       local_ready_o,
  input  logic [5:0]                                 local_row_i,
  input  logic [P_NUM_CHIPS-1:0][groq_pkg::STREAM_WIDTH-1:0] local_data_i,

  // Dragonfly Routing & Link Fault Injection Control
  input  logic [1:0]                                 cluster_route_mode_i,
  input  logic                                       ring_dir_west_i,
  input  logic [P_NUM_CHIPS-1:0]                     congestion_mask_i,
  input  logic [2:0]                                 butterfly_stage_i,
  input  logic [P_NUM_CHIPS-1:0]                     link_delay_en_i,
  input  logic [15:0]                                expected_flight_cycles_i,
  input  logic [P_NUM_CHIPS-1:0]                     pcs_err_inject_en_i,
  input  logic [15:0]                                pcs_err_inject_mask_i,

  // Observability & Fault Telemetry
  output logic [P_NUM_CHIPS-1:0][groq_pkg::NUM_SLICES-1:0][15:0] chip_pc_slice_o,
  output logic [P_NUM_CHIPS-1:0][groq_pkg::NUM_SLICES-1:0]       chip_slice_halted_o,
  output logic [P_NUM_CHIPS-1:0]                     c2c_tx_valid_o,
  output logic [P_NUM_CHIPS-1:0]                     deskew_release_o,
  output logic [P_NUM_CHIPS-1:0][2:0]                routed_dst_o,
  output logic [P_NUM_CHIPS-1:0]                     sink_valid_o,
  output logic [P_NUM_CHIPS-1:0]                     readback_valid_o,
  output logic [P_NUM_CHIPS-1:0][groq_pkg::STREAM_WIDTH-1:0] readback_data_o,
  output logic [P_NUM_CHIPS-1:0]                     crc16_err_o,
  output logic [P_NUM_CHIPS-1:0]                     realsync_err_o,
  output logic [P_NUM_CHIPS-1:0]                     ecc_double_err_o,
  output logic                                       imem_oob_fault_o,
  output logic                                       fault_sticky_o
);

  logic [P_NUM_CHIPS-1:0][groq_pkg::NUM_SLICES-1:0][groq_pkg::VLIW_INSTR_BITS-1:0] imem_bundles;
  logic [P_NUM_CHIPS-1:0][groq_pkg::NUM_SLICES-1:0] imem_oob;
  logic [15:0] global_cycle_q;
  logic        dma_parity_err;
  logic [P_NUM_CHIPS-1:0] chip_icu_en;

  assign chip_icu_en = (run_enable_i && (&pcs_link_up_o) && !dma_busy_o) ? chip_mask_i : '0;
  assign exec_cycles_o = global_cycle_q;
  assign imem_oob_fault_o = |imem_oob;

  for (genvar c = 0; c < P_NUM_CHIPS; c++) begin : gen_imem
    wire chip_wr = imem_wr_en_i && !run_enable_i && (imem_wr_bcast_i || (imem_wr_chip_i == 3'(c)));
    groq_lpu_imem #(
      .P_NUM_SLICES (groq_pkg::NUM_SLICES),
      .P_DEPTH      (P_IMEM_DEPTH),
      .P_ADDR_W     (P_IMEM_AW)
    ) u_imem (
      .clk        (clk),
      .rst_n      (rst_n),
      .wr_en_i    (chip_wr),
      .wr_slice_i (imem_wr_slice_i),
      .wr_addr_i  (imem_wr_addr_i),
      .wr_data_i  (imem_wr_data_i),
      .pc_slice_i (chip_pc_slice_o[c]),
      .pc_row_i   ('0),
      .bundle_o   (imem_bundles[c]),
      .pc_oob_o   (imem_oob[c])
    );
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      global_cycle_q <= 16'd0;
      fault_sticky_o <= 1'b0;
    end else begin
      if (|chip_icu_en && !all_halted_o) begin
        global_cycle_q <= global_cycle_q + 16'd1;
      end
      if (dma_parity_err || (|ecc_double_err_o) || (|realsync_err_o) || imem_oob_fault_o) begin
        fault_sticky_o <= 1'b1;
      end
    end
  end

  groq_dragonfly_8chip_cluster #(
    .P_NUM_CHIPS  (P_NUM_CHIPS),
    .P_LOCAL_FILL (P_LOCAL_FILL),
    .P_SNAPSHOT   (P_SNAPSHOT),
    .P_MXM_INT8_ONLY (P_MXM_INT8_ONLY)
  ) u_cluster (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .chip_icu_enable_i        (chip_icu_en),
    .chip_imem_vliw_bundle_i  (imem_bundles),
    .chip_pc_slice_o          (chip_pc_slice_o),
    .chip_slice_halted_o      (chip_slice_halted_o),
    .global_cycle_i           (global_cycle_q),
    .dma_target_chip_i        (dma_target_chip_i),
    .dma_bcast_all_chips_i    (dma_bcast_all_chips_i),
    .dma_vliw_sram_busy_i     (|chip_icu_en),
    .dma_desc_push_valid_i    (dma_desc_push_valid_i && !run_enable_i),
    .dma_desc_push_data_i     (dma_desc_push_data_i),
    .dma_desc_push_ready_o    (dma_desc_push_ready_o),
    .dma_payload_valid_i      (dma_payload_valid_i && !run_enable_i),
    .dma_payload_data_i       (dma_payload_data_i),
    .dma_payload_parity_i     (dma_payload_parity_i),
    .dma_payload_ready_o      (dma_payload_ready_o),
    .dma_busy_o               (dma_busy_o),
    .dma_window_stall_o       (),
    .dma_parity_err_o         (dma_parity_err),
    .dma_done_irq_o           (dma_done_irq_o),
    .dma_completed_desc_cnt_o (),
    .dma_beats_transferred_o  (),
    .cluster_route_mode_i     (cluster_route_mode_i),
    .ring_dir_west_i          (ring_dir_west_i),
    .congestion_mask_i        (congestion_mask_i),
    .butterfly_stage_i        (butterfly_stage_i),
    .pcs_link_enable_i        (1'b1),
    .pcs_scramble_en_i        (1'b1),
    .pcs_rx_ts1_seen_i        (1'b1),
    .pcs_rx_ts2_seen_i        (1'b1),
    .pcs_deskew_done_i        (1'b1),
    .pcs_retrain_req_i        (1'b0),
    .link_delay_en_i          (link_delay_en_i),
    .expected_flight_cycles_i (expected_flight_cycles_i),
    .pcs_err_inject_en_i      (pcs_err_inject_en_i),
    .pcs_err_inject_mask_i    (pcs_err_inject_mask_i),
    .mem_err_inject_en_i      ('0),
    .mem_err_inject_mask_i    ('0),
    .cluster_all_halted_o     (all_halted_o),
    .cluster_any_barrier_o    (),
    .cluster_pcs_link_up_o    (pcs_link_up_o),
    .cluster_crc16_err_o      (crc16_err_o),
    .cluster_realsync_err_o   (realsync_err_o),
    .cluster_ecc_single_err_o (),
    .cluster_ecc_double_err_o (ecc_double_err_o),
    .cluster_c2c_tx_valid_o   (c2c_tx_valid_o),
    .cluster_deskew_release_o (deskew_release_o),
    .cluster_routed_dst_o     (routed_dst_o),
    .cluster_nim_rx_data_o    (),
    .cluster_sink_valid_o     (sink_valid_o),
    .cluster_readback_valid_o (readback_valid_o),
    .cluster_readback_data_o  (readback_data_o),
    .local_write_i            (local_write_i && !run_enable_i),
    .local_ready_o            (local_ready_o),
    .local_row_i              (local_row_i),
    .local_data_i             (local_data_i)
  );

endmodule : groq_programmable_cluster

`endif // GROQ_PROGRAMMABLE_CLUSTER_SV
