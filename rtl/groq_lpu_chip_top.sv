// =============================================================================
// File: rtl/groq_lpu_chip_top.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Physical Single-Chip Tapeout Top-Level Wrapper.
//              Integrates the complete 8-Slice Groq LPU (groq_lpu_top:
//              NIM + MEM_W + SXM + VXM + MXM_W + ICU + MXM_E + MEM_E +
//              32-Stream Fabric), On-Chip 8-Slice 144b VLIW IMEM, and the
//              64B/66B Dragonfly C2C SerDes PCS (groq_c2c_serdes_pcs) with
//              realistic chip-boundary IO (~880 pins) for full-chip physical
//              synthesis, P&R, CTS, routing, and STA signoff.
// =============================================================================
`ifndef GROQ_LPU_CHIP_TOP_SV
`define GROQ_LPU_CHIP_TOP_SV

`include "groq_pkg.sv"

module groq_lpu_chip_top #(
  parameter int unsigned P_MEM_BANKS       = 4,
  parameter int unsigned P_MEM_BANK_ID_W   = 2,
  parameter int unsigned P_MEM_ADDR_W      = 3,
  parameter int unsigned P_IMEM_ADDR_W     = 3,
  parameter bit          P_MXM_ENABLE_FP8  = 1'b0,
  parameter bit          P_MXM_ENABLE_FP16 = 1'b0
) (
  input  logic                                     clk,
  input  logic                                     rst_n,

  // Global Execution & RealSync Chip Identity
  input  logic                                     icu_enable_i,
  input  logic [3:0]                               local_chip_id_i,
  input  logic [15:0]                              expected_flight_cycles_i,
  input  logic                                     realsync_ext_adj_en_i,
  input  logic signed [15:0]                       realsync_ext_adj_val_i,

  // On-Chip 8-Slice 144-bit VLIW IMEM Load Port
  input  logic                                     imem_wr_en_i,
  input  logic [2:0]                               imem_wr_slice_i,
  input  logic [P_IMEM_ADDR_W-1:0]                 imem_wr_addr_i,
  input  logic [groq_pkg::VLIW_INSTR_BITS-1:0]     imem_wr_data_i,

  // Host DMA SRAM Preload Port (West / East Hemisphere Shared Bus)
  input  logic                                     host_mem_wr_en_i,
  input  logic                                     host_mem_is_east_i,
  input  logic [P_MEM_BANK_ID_W-1:0]               host_mem_bank_i,
  input  logic [P_MEM_ADDR_W-1:0]                  host_mem_addr_i,
  input  logic [groq_pkg::STREAM_WIDTH-1:0]        host_mem_data_i,

  // Dragonfly Chip-to-Chip (C2C) 64B/66B SerDes Physical Link
  input  logic                                     c2c_link_enable_i,
  input  logic                                     c2c_scramble_en_i,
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

  // Stream Fabric Observability & Chip Telemetry
  input  logic [2:0]                               obs_slice_sel_i,
  input  logic [3:0]                               obs_stream_sel_i,
  output logic                                     obs_east_valid_o,
  output logic [groq_pkg::STREAM_WIDTH-1:0]        obs_east_data_o,
  output logic                                     obs_west_valid_o,
  output logic [groq_pkg::STREAM_WIDTH-1:0]        obs_west_data_o,
  output logic [groq_pkg::NUM_SLICES-1:0]          slice_halted_o,
  output logic [7:0]                               fault_flags_o,
  output logic signed [15:0]                       vxm_reduce_sum_o,
  output logic signed [7:0]                        vxm_reduce_max_o
);

  localparam int IMEM_DEPTH = (1 << P_IMEM_ADDR_W);

  // ---------------------------------------------------------------------------
  // 1. Compact On-Chip 8-Slice 144-bit VLIW IMEM Bank
  // ---------------------------------------------------------------------------
  logic [groq_pkg::VLIW_INSTR_BITS-1:0] imem_q [groq_pkg::NUM_SLICES][IMEM_DEPTH];
  logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::VLIW_INSTR_BITS-1:0] imem_bundle;
  logic [groq_pkg::NUM_SLICES-1:0][15:0] pc_slice;
  logic [groq_pkg::NUM_SLICES-1:0]       imem_fetch_en;
  logic [groq_pkg::NUM_SLICES-1:0]       slice_vliw_valid;
  logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::VLIW_INSTR_BITS-1:0] slice_vliw_bundle;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int s = 0; s < groq_pkg::NUM_SLICES; s++) begin
        for (int a = 0; a < IMEM_DEPTH; a++) begin
          imem_q[s][a] <= '0;
        end
      end
    end else if (imem_wr_en_i) begin
      imem_q[imem_wr_slice_i][imem_wr_addr_i] <= imem_wr_data_i;
    end
  end

  always_comb begin
    for (int s = 0; s < groq_pkg::NUM_SLICES; s++) begin
      imem_bundle[s] = imem_q[s][pc_slice[s][P_IMEM_ADDR_W-1:0]];
    end
  end

  // ---------------------------------------------------------------------------
  // 2. Internal C2C NIM <-> PCS & Stream Fabric Interconnect
  // ---------------------------------------------------------------------------
  logic                                     nim_tx_valid;
  logic [groq_pkg::STREAM_WIDTH-1:0]        nim_tx_data;
  logic [15:0]                              nim_tx_timestamp;
  logic [3:0]                               nim_tx_dst_chip;
  logic [7:0]                               nim_tx_crc8;
  logic [1:0]                               nim_tx_port_sel;

  logic                                     pcs_rx_valid;
  logic [groq_pkg::STREAM_WIDTH-1:0]        pcs_rx_data;
  logic [3:0]                               pcs_rx_dst_chip;
  logic [3:0]                               pcs_rx_hop_cnt;
  logic [3:0]                               pcs_rx_opcode;
  logic [3:0]                               pcs_rx_seq_num;
  logic                                     pcs_rx_crc16_err;
  logic                                     pcs_rx_sync_err;
  logic                                     pcs_tx_ready;
  logic [1:0]                               pcs_tx_sync_hdr;
  logic [15:0]                              pcs_tx_crc16;
  logic [15:0]                              pcs_tx_meta;
  logic [groq_pkg::STREAM_WIDTH-1:0]        pcs_tx_scram_payload;
  logic [3:0]                               pcs_tx_seq_num;
  logic [2:0]                               pcs_link_state;
  logic [7:0]                               pcs_measured_skew;

  logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::NUM_EAST_STREAMS-1:0]                            stream_valid_east;
  logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::NUM_EAST_STREAMS-1:0][groq_pkg::STREAM_WIDTH-1:0] stream_data_east;
  logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::NUM_WEST_STREAMS-1:0]                            stream_valid_west;
  logic [groq_pkg::NUM_SLICES-1:0][groq_pkg::NUM_WEST_STREAMS-1:0][groq_pkg::STREAM_WIDTH-1:0] stream_data_west;

  logic        collision_fault, collision_sticky;
  logic [groq_pkg::NUM_SLICES-1:0] barrier_waiting;
  logic        barrier_release_pulse;
  logic [15:0] barrier_release_cnt;
  logic [63:0] realsync_aligned_time;
  logic        realsync_drift_fault;
  logic        deskew_release_valid;
  logic signed [15:0] nim_measured_skew;
  logic        nim_crc_err;
  logic [1:0]  ecc_single_err, ecc_double_err, bank_conflict_err;
  logic [15:0] gated_hop_count;
  logic [4:0]  zero_skip_count_w, zero_skip_count_e;
  logic        mul_gate_active, lut_gate_active;

  // ---------------------------------------------------------------------------
  // 3. Complete 8-Slice Groq LPU Core (NIM + MEM_W + SXM + VXM + MXM_W + ICU + MXM_E + MEM_E)
  // ---------------------------------------------------------------------------
  groq_lpu_top #(
    .P_MEM_BANKS       (P_MEM_BANKS),
    .P_MEM_BANK_ID_W   (P_MEM_BANK_ID_W),
    .P_MEM_ADDR_W      (P_MEM_ADDR_W),
    .P_SNAPSHOT        (1'b0),
    .P_MXM_ENABLE_FP8  (P_MXM_ENABLE_FP8),
    .P_MXM_ENABLE_FP16 (P_MXM_ENABLE_FP16)
  ) u_lpu_core (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .icu_enable_i             (icu_enable_i),
    .imem_vliw_bundle_i       (imem_bundle),
    .imem_fetch_en_o          (imem_fetch_en),
    .pc_slice_o               (pc_slice),
    .slice_vliw_valid_o       (slice_vliw_valid),
    .slice_vliw_bundle_o      (slice_vliw_bundle),
    .slice_halted_o           (slice_halted_o),

    .ext_east_inject_en_i     ('0),
    .ext_east_inject_data_i   ('0),
    .ext_west_inject_en_i     ('0),
    .ext_west_inject_data_i   ('0),
    .ext_overwrite_allow_i    (1'b0),

    .stream_valid_east_o      (stream_valid_east),
    .stream_data_east_o       (stream_data_east),
    .stream_valid_west_o      (stream_valid_west),
    .stream_data_west_o       (stream_data_west),

    .host_mem_w_wr_en_i       (host_mem_wr_en_i && !host_mem_is_east_i),
    .host_mem_w_bank_i        (host_mem_bank_i),
    .host_mem_w_addr_i        (host_mem_addr_i),
    .host_mem_w_data_i        (host_mem_data_i),

    .host_mem_e_wr_en_i       (host_mem_wr_en_i && host_mem_is_east_i),
    .host_mem_e_bank_i        (host_mem_bank_i),
    .host_mem_e_addr_i        (host_mem_addr_i),
    .host_mem_e_data_i        (host_mem_data_i),

    .mem_err_inject_en_i      (1'b0),
    .mem_err_inject_mask_i    ('0),

    .local_chip_id_i          (local_chip_id_i),
    .expected_flight_cycles_i (expected_flight_cycles_i),
    .realsync_ext_adj_en_i    (realsync_ext_adj_en_i),
    .realsync_ext_adj_val_i   (realsync_ext_adj_val_i),

    .c2c_rx_valid_i           (pcs_rx_valid),
    .c2c_rx_data_i            (pcs_rx_data),
    .c2c_rx_tx_timestamp_i    (c2c_rx_tx_timestamp_i),
    .c2c_rx_dst_chip_i        (pcs_rx_dst_chip),
    .c2c_rx_crc8_i            (c2c_rx_crc8_i),

    .c2c_tx_valid_o           (nim_tx_valid),
    .c2c_tx_data_o            (nim_tx_data),
    .c2c_tx_timestamp_o       (nim_tx_timestamp),
    .c2c_tx_dst_chip_o        (nim_tx_dst_chip),
    .c2c_tx_crc8_o            (nim_tx_crc8),
    .c2c_tx_port_sel_o        (nim_tx_port_sel),

    .collision_fault_o        (collision_fault),
    .collision_sticky_o       (collision_sticky),
    .barrier_waiting_o        (barrier_waiting),
    .barrier_release_pulse_o  (barrier_release_pulse),
    .barrier_release_cnt_o    (barrier_release_cnt),
    .realsync_aligned_time_o  (realsync_aligned_time),
    .realsync_drift_fault_o   (realsync_drift_fault),
    .deskew_release_valid_o   (deskew_release_valid),
    .measured_skew_o          (nim_measured_skew),
    .c2c_crc_err_o            (nim_crc_err),

    .ecc_single_err_o         (ecc_single_err),
    .ecc_double_err_o         (ecc_double_err),
    .bank_conflict_err_o      (bank_conflict_err),

    .gated_hop_count_o        (gated_hop_count),
    .zero_skip_count_w_o      (zero_skip_count_w),
    .zero_skip_count_e_o      (zero_skip_count_e),
    .mul_gate_active_o        (mul_gate_active),
    .lut_gate_active_o        (lut_gate_active),
    .vxm_reduce_sum_o         (vxm_reduce_sum_o),
    .vxm_reduce_max_o         (vxm_reduce_max_o)
  );

  // ---------------------------------------------------------------------------
  // 4. Dragonfly 64B/66B C2C SerDes PCS + Go-Back-N Replay Engine
  // ---------------------------------------------------------------------------
  groq_c2c_serdes_pcs u_c2c_pcs (
    .clk                    (clk),
    .rst_n                  (rst_n),
    .link_enable_i          (c2c_link_enable_i),
    .scramble_en_i          (c2c_scramble_en_i),
    .rx_ts1_seen_i          (c2c_rx_ts1_seen_i),
    .rx_ts2_seen_i          (c2c_rx_ts2_seen_i),
    .deskew_done_i          (c2c_deskew_done_i),
    .retrain_req_i          (c2c_retrain_req_i),
    .local_realsync_cnt_i   (realsync_aligned_time[7:0]),
    .rx_beacon_ts_i         (c2c_rx_tx_timestamp_i[7:0]),

    .tx_flit_valid_i        (nim_tx_valid),
    .tx_flit_data_i         (nim_tx_data),
    .tx_dst_chip_i          (nim_tx_dst_chip),
    .tx_hop_cnt_i           ({2'b00, nim_tx_port_sel}),
    .tx_opcode_i            (nim_tx_crc8[3:0]),
    .tx_ready_o             (pcs_tx_ready),

    .nack_req_i             (c2c_nack_req_i),
    .nack_seq_i             (c2c_nack_seq_i),

    .phy_tx_valid_o         (phy_tx_valid_o),
    .phy_tx_frame_o         (phy_tx_frame_o),
    .tx_sync_hdr_o          (pcs_tx_sync_hdr),
    .tx_crc16_o             (pcs_tx_crc16),
    .tx_meta_o              (pcs_tx_meta),
    .tx_scrambled_payload_o (pcs_tx_scram_payload),
    .replay_active_o        (c2c_replay_active_o),
    .tx_seq_num_o           (pcs_tx_seq_num),

    .phy_rx_valid_i         (phy_rx_valid_i),
    .phy_rx_frame_i         (phy_rx_frame_i),

    .rx_flit_valid_o        (pcs_rx_valid),
    .rx_flit_data_o         (pcs_rx_data),
    .rx_dst_chip_o          (pcs_rx_dst_chip),
    .rx_hop_cnt_o           (pcs_rx_hop_cnt),
    .rx_opcode_o            (pcs_rx_opcode),
    .rx_seq_num_o           (pcs_rx_seq_num),
    .rx_crc16_err_o         (pcs_rx_crc16_err),
    .rx_sync_err_o          (pcs_rx_sync_err),
    .nack_req_o             (c2c_nack_req_o),
    .nack_seq_o             (c2c_nack_seq_o),

    .link_state_o           (pcs_link_state),
    .link_up_o              (c2c_link_up_o),
    .measured_skew_o        (pcs_measured_skew)
  );

  // ---------------------------------------------------------------------------
  // 5. Registered Stream Fabric Observation Mux & Fault Aggregation
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      obs_east_valid_o <= 1'b0;
      obs_east_data_o  <= '0;
      obs_west_valid_o <= 1'b0;
      obs_west_data_o  <= '0;
      fault_flags_o    <= '0;
    end else begin
      obs_east_valid_o <= stream_valid_east[obs_slice_sel_i][obs_stream_sel_i];
      obs_east_data_o  <= stream_data_east[obs_slice_sel_i][obs_stream_sel_i];
      obs_west_valid_o <= stream_valid_west[obs_slice_sel_i][obs_stream_sel_i];
      obs_west_data_o  <= stream_data_west[obs_slice_sel_i][obs_stream_sel_i];
      fault_flags_o    <= {
        pcs_rx_sync_err,
        pcs_rx_crc16_err,
        nim_crc_err,
        realsync_drift_fault,
        collision_sticky,
        |bank_conflict_err,
        |ecc_double_err,
        |ecc_single_err
      };
    end
  end

endmodule

`endif // GROQ_LPU_CHIP_TOP_SV
