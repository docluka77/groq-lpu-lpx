// =============================================================================
// File: rtl/groq_csr_ctrl.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Production Host Control Plane (APB3-Compliant 32-Bit MMIO CSR).
//              Provides silicon identification, deterministic execution control,
//              glitch-free core soft-reset, RW1C sticky fault logging, IRQ
//              masking/status, RealSync calibration, L*di/dt Power Droop &
//              thermal thresholds, MBIST/eFuse SRAM repair control, ECC fault
//              injection & telemetry counters, and 64-bit performance counters.
// =============================================================================
`ifndef GROQ_CSR_CTRL_SV
`define GROQ_CSR_CTRL_SV

`include "groq_pkg.sv"

module groq_csr_ctrl #(
  parameter int unsigned P_NUM_SUPERLANES = 1,
  parameter int unsigned P_MEM_BANKS      = 4,
  parameter int unsigned P_MEM_ADDR_W     = 10
) (
  input  logic                          clk,
  input  logic                          rst_n,

  // APB3-Compatible 32-Bit Host MMIO Slave Interface
  input  logic                          psel_i,
  input  logic                          penable_i,
  input  logic                          pwrite_i,
  input  logic [11:0]                   paddr_i,
  input  logic [31:0]                   pwdata_i,
  output logic [31:0]                   prdata_o,
  output logic                          pready_o,
  output logic                          pslverr_o,
  output logic                          irq_o,

  // Driven Control Outputs to Chip Core / Peripherals
  output logic                          soft_rst_o,
  output logic                          icu_enable_o,
  output logic [3:0]                    local_chip_id_o,
  output logic                          c2c_link_enable_o,
  output logic                          c2c_scramble_en_o,
  output logic                          droop_enable_o,
  output logic                          mbist_en_o,
  output logic                          mem_err_inject_en_o,
  output logic [P_MEM_BANKS-1:0]        mem_sleep_n_o,
  output logic [15:0]                   expected_flight_cycles_o,
  output logic                          realsync_ext_adj_en_o,
  output logic signed [15:0]            realsync_ext_adj_val_o,

  // Power Droop & Thermal Config
  output logic [7:0]                    droop_max_didt_step_o,
  output logic [7:0]                    droop_prewarm_target_o,
  output logic                          droop_prewarm_hint_o,
  output logic [11:0]                   droop_vdd_nominal_mv_o,
  output logic [11:0]                   droop_emerg_thresh_mv_o,

  // SRAM eFuse Row-Repair & Fault Injection Config
  output logic [P_MEM_BANKS-1:0]        bank_repair_en_w_o,
  output logic [P_MEM_ADDR_W-1:0]       bank_repair_addr_w_o,
  output logic [P_MEM_BANKS-1:0]        bank_repair_en_e_o,
  output logic [P_MEM_ADDR_W-1:0]       bank_repair_addr_e_o,
  output logic [143:0]                  mem_err_inject_mask_o,

  // Stream Observability Mux Control
  output logic [2:0]                    obs_slice_sel_o,
  output logic [3:0]                    obs_stream_sel_o,

  // Live Status & Fault Pulse Inputs from Core / Peripherals
  input  logic [groq_pkg::NUM_SLICES-1:0] slice_halted_i,
  input  logic                          c2c_link_up_i,
  input  logic                          c2c_replay_active_i,
  input  logic                          dma_busy_i,
  input  logic                          dma_done_irq_i,
  input  logic                          dma_parity_err_i,
  input  logic [7:0]                    dma_completed_desc_cnt_i,
  input  logic [15:0]                   dma_beats_transferred_i,
  input  logic                          mbist_done_i,
  input  logic                          mbist_fail_i,
  input  logic                          droop_emerg_throttle_i,
  input  logic [11:0]                   droop_vdd_est_mv_i,
  input  logic [7:0]                    droop_eff_current_i,
  input  logic [7:0]                    droop_thermal_temp_c_i,
  input  logic [7:0]                    droop_dummy_bleed_mask_i,
  input  logic [15:0]                   droop_mitigated_events_i,
  input  logic [1:0]                    ecc_single_err_i,
  input  logic [1:0]                    ecc_double_err_i,
  input  logic [1:0]                    bank_conflict_err_i,
  input  logic                          collision_sticky_i,
  input  logic                          realsync_drift_fault_i,
  input  logic                          nim_crc_err_i,
  input  logic                          pcs_crc16_err_i,
  input  logic                          pcs_sync_err_i,
  input  logic                          imem_oob_fault_i,
  input  logic signed [15:0]            vxm_reduce_sum_i,
  input  logic signed [7:0]             vxm_reduce_max_i,
  input  logic [4:0]                    zero_skip_count_w_i,
  input  logic [4:0]                    zero_skip_count_e_i
);

  // ---------------------------------------------------------------------------
  // Register Offsets (Byte-Addressed, 4-Byte Aligned)
  // ---------------------------------------------------------------------------
  localparam logic [11:0] REG_CHIP_ID          = 12'h000;
  localparam logic [11:0] REG_VERSION          = 12'h004;
  localparam logic [11:0] REG_CTRL             = 12'h008;
  localparam logic [11:0] REG_STATUS           = 12'h00C;
  localparam logic [11:0] REG_FAULT_STATUS     = 12'h010;
  localparam logic [11:0] REG_IRQ_ENABLE       = 12'h014;
  localparam logic [11:0] REG_IRQ_STATUS       = 12'h018;
  localparam logic [11:0] REG_REALSYNC_CFG     = 12'h020;
  localparam logic [11:0] REG_REALSYNC_CTRL    = 12'h024;
  localparam logic [11:0] REG_DROOP_CFG        = 12'h028;
  localparam logic [11:0] REG_DROOP_THRESH     = 12'h02C;
  localparam logic [11:0] REG_DROOP_TELEM      = 12'h030;
  localparam logic [11:0] REG_EFUSE_REPAIR_W   = 12'h034;
  localparam logic [11:0] REG_EFUSE_REPAIR_E   = 12'h038;
  localparam logic [11:0] REG_ERR_INJ_MASK_0   = 12'h03C;
  localparam logic [11:0] REG_ERR_INJ_MASK_1   = 12'h040;
  localparam logic [11:0] REG_PERF_CYCLE_LO    = 12'h044;
  localparam logic [11:0] REG_PERF_CYCLE_HI    = 12'h048;
  localparam logic [11:0] REG_PERF_ACTIVE_CYC  = 12'h04C;
  localparam logic [11:0] REG_ECC_SEC_CNT      = 12'h050;
  localparam logic [11:0] REG_ECC_DED_CNT      = 12'h054;
  localparam logic [11:0] REG_DROOP_DMA_CNT    = 12'h058;
  localparam logic [11:0] REG_OBS_CTRL         = 12'h05C;
  localparam logic [11:0] REG_VXM_TELEM        = 12'h060;

  localparam logic [31:0] CHIP_ID_CONST  = 32'h4752_5133; // "GRQ3"
  localparam logic [31:0] VERSION_CONST  = {8'd1, 8'd0, 8'(P_NUM_SUPERLANES), 8'(groq_pkg::NUM_SLICES)};

  // ---------------------------------------------------------------------------
  // Internal State Registers
  // ---------------------------------------------------------------------------
  logic [31:0] ctrl_q;
  logic [11:0] fault_sticky_q;
  logic [15:0] irq_enable_q;
  logic [15:0] irq_status_q;
  logic [15:0] expected_flight_q;
  logic signed [15:0] realsync_adj_val_q;
  logic        realsync_adj_pulse_q;
  logic [7:0]  droop_max_didt_q;
  logic [7:0]  droop_prewarm_tgt_q;
  logic        droop_prewarm_hint_q;
  logic [11:0] droop_vdd_nom_q;
  logic [11:0] droop_emerg_thresh_q;
  logic [P_MEM_BANKS-1:0]  repair_en_w_q, repair_en_e_q;
  logic [P_MEM_ADDR_W-1:0] repair_addr_w_q, repair_addr_e_q;
  logic [31:0] err_inj_lo_q, err_inj_hi_q;
  logic [63:0] perf_cycle_q;
  logic [31:0] perf_active_cyc_q;
  logic [31:0] ecc_sec_cnt_q;
  logic [31:0] ecc_ded_cnt_q;
  logic [2:0]  obs_slice_sel_q;
  logic [3:0]  obs_stream_sel_q;

  logic        all_halted_prev_q;
  logic        mbist_done_prev_q;

  wire all_halted_c = &slice_halted_i;
  wire apb_write    = psel_i && penable_i && pwrite_i;
  wire apb_read     = psel_i && !pwrite_i;

  wire [11:0] fault_live_c = {
    mbist_fail_i,
    imem_oob_fault_i,
    droop_emerg_throttle_i,
    dma_parity_err_i,
    pcs_sync_err_i,
    pcs_crc16_err_i,
    nim_crc_err_i,
    realsync_drift_fault_i,
    collision_sticky_i,
    (|bank_conflict_err_i),
    (|ecc_double_err_i),
    (|ecc_single_err_i)
  };

  wire all_halted_rise = all_halted_c && !all_halted_prev_q;
  wire mbist_done_rise = mbist_done_i && !mbist_done_prev_q;
  wire [15:0] irq_events_c = {
    1'b0,
    mbist_done_rise,
    dma_done_irq_i,
    all_halted_rise,
    fault_live_c
  };

  // Drive outputs
  assign pready_o                = 1'b1;
  assign icu_enable_o            = ctrl_q[0] && !ctrl_q[1];
  assign soft_rst_o              = ctrl_q[1];
  assign c2c_link_enable_o       = ctrl_q[2];
  assign c2c_scramble_en_o       = ctrl_q[3];
  assign droop_enable_o          = ctrl_q[4];
  assign mbist_en_o              = ctrl_q[5];
  assign mem_err_inject_en_o     = ctrl_q[6];
  assign local_chip_id_o         = ctrl_q[11:8];
  assign mem_sleep_n_o           = ~ctrl_q[16 +: P_MEM_BANKS];
  assign expected_flight_cycles_o = expected_flight_q;
  assign realsync_ext_adj_en_o   = realsync_adj_pulse_q;
  assign realsync_ext_adj_val_o  = realsync_adj_val_q;
  assign droop_max_didt_step_o   = droop_max_didt_q;
  assign droop_prewarm_target_o  = droop_prewarm_tgt_q;
  assign droop_prewarm_hint_o    = droop_prewarm_hint_q;
  assign droop_vdd_nominal_mv_o  = droop_vdd_nom_q;
  assign droop_emerg_thresh_mv_o = droop_emerg_thresh_q;
  assign bank_repair_en_w_o      = repair_en_w_q;
  assign bank_repair_addr_w_o    = repair_addr_w_q;
  assign bank_repair_en_e_o      = repair_en_e_q;
  assign bank_repair_addr_e_o    = repair_addr_e_q;
  assign mem_err_inject_mask_o   = {80'd0, err_inj_hi_q, err_inj_lo_q};
  assign obs_slice_sel_o         = obs_slice_sel_q;
  assign obs_stream_sel_o        = obs_stream_sel_q;
  assign irq_o                   = |(irq_status_q & irq_enable_q);

  // ---------------------------------------------------------------------------
  // Sequential CSR Writes, Sticky Faults (RW1C) & Performance Counters
  // ---------------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ctrl_q               <= 32'h0000_001C; // droop_en=1, c2c_scramble_en=1, c2c_link_en=1
      fault_sticky_q       <= 12'd0;
      irq_enable_q         <= 16'd0;
      irq_status_q         <= 16'd0;
      expected_flight_q    <= 16'd4;
      realsync_adj_val_q   <= 16'sd0;
      realsync_adj_pulse_q <= 1'b0;
      droop_max_didt_q     <= 8'd32;
      droop_prewarm_tgt_q  <= 8'd128;
      droop_prewarm_hint_q <= 1'b0;
      droop_vdd_nom_q      <= 12'd850;
      droop_emerg_thresh_q <= 12'd700;
      repair_en_w_q        <= '0;
      repair_addr_w_q      <= '0;
      repair_en_e_q        <= '0;
      repair_addr_e_q      <= '0;
      err_inj_lo_q         <= 32'd0;
      err_inj_hi_q         <= 32'd0;
      perf_cycle_q         <= 64'd0;
      perf_active_cyc_q    <= 32'd0;
      ecc_sec_cnt_q        <= 32'd0;
      ecc_ded_cnt_q        <= 32'd0;
      obs_slice_sel_q      <= 3'd0;
      obs_stream_sel_q     <= 4'd0;
      all_halted_prev_q    <= 1'b0;
      mbist_done_prev_q    <= 1'b0;
    end else begin
      realsync_adj_pulse_q <= 1'b0;
      all_halted_prev_q    <= all_halted_c;
      mbist_done_prev_q    <= mbist_done_i;

      // Monotonic 64-bit cycle counter & active execution counter
      perf_cycle_q <= perf_cycle_q + 64'd1;
      if (ctrl_q[1]) begin
        perf_active_cyc_q <= 32'd0;
      end else if (icu_enable_o && !all_halted_c) begin
        perf_active_cyc_q <= perf_active_cyc_q + 32'd1;
      end

      // Saturating ECC error counters
      if ((|ecc_single_err_i) && (ecc_sec_cnt_q != 32'hFFFF_FFFF)) begin
        ecc_sec_cnt_q <= ecc_sec_cnt_q + 32'd1;
      end
      if ((|ecc_double_err_i) && (ecc_ded_cnt_q != 32'hFFFF_FFFF)) begin
        ecc_ded_cnt_q <= ecc_ded_cnt_q + 32'd1;
      end

      // Sticky fault & IRQ latching (newly asserted events win over stale state)
      fault_sticky_q <= fault_sticky_q | fault_live_c;
      irq_status_q   <= irq_status_q | irq_events_c;

      // APB3 Register Write Decode
      if (apb_write) begin
        case (paddr_i)
          REG_CTRL:           ctrl_q <= pwdata_i;
          REG_FAULT_STATUS:   fault_sticky_q <= (fault_sticky_q & ~pwdata_i[11:0]) | fault_live_c;
          REG_IRQ_ENABLE:     irq_enable_q   <= pwdata_i[15:0];
          REG_IRQ_STATUS:     irq_status_q   <= (irq_status_q & ~pwdata_i[15:0]) | irq_events_c;
          REG_REALSYNC_CFG: begin
            expected_flight_q  <= pwdata_i[15:0];
            realsync_adj_val_q <= $signed(pwdata_i[31:16]);
          end
          REG_REALSYNC_CTRL:  realsync_adj_pulse_q <= pwdata_i[0];
          REG_DROOP_CFG: begin
            droop_max_didt_q     <= pwdata_i[7:0];
            droop_prewarm_tgt_q  <= pwdata_i[15:8];
            droop_vdd_nom_q      <= pwdata_i[27:16];
            droop_prewarm_hint_q <= pwdata_i[28];
          end
          REG_DROOP_THRESH:   droop_emerg_thresh_q <= pwdata_i[11:0];
          REG_EFUSE_REPAIR_W: begin
            repair_en_w_q   <= pwdata_i[P_MEM_BANKS-1:0];
            repair_addr_w_q <= pwdata_i[4 +: P_MEM_ADDR_W];
          end
          REG_EFUSE_REPAIR_E: begin
            repair_en_e_q   <= pwdata_i[P_MEM_BANKS-1:0];
            repair_addr_e_q <= pwdata_i[4 +: P_MEM_ADDR_W];
          end
          REG_ERR_INJ_MASK_0: err_inj_lo_q <= pwdata_i;
          REG_ERR_INJ_MASK_1: err_inj_hi_q <= pwdata_i;
          REG_OBS_CTRL: begin
            obs_slice_sel_q  <= pwdata_i[2:0];
            obs_stream_sel_q <= pwdata_i[6:3];
          end
          default: ;
        endcase
      end
    end
  end

  // ---------------------------------------------------------------------------
  // Combinational APB3 Read Mux & Address Decode Error Flag
  // ---------------------------------------------------------------------------
  wire [7:0] zero_skip_sum_c = {3'd0, zero_skip_count_w_i} + {3'd0, zero_skip_count_e_i};

  always_comb begin
    prdata_o  = 32'd0;
    pslverr_o = 1'b0;
    if (apb_read || apb_write) begin
      case (paddr_i)
        REG_CHIP_ID:        prdata_o = CHIP_ID_CONST;
        REG_VERSION:        prdata_o = VERSION_CONST;
        REG_CTRL:           prdata_o = ctrl_q;
        REG_STATUS:         prdata_o = {
          dma_completed_desc_cnt_i,
          droop_thermal_temp_c_i,
          (|fault_sticky_q),
          droop_emerg_throttle_i,
          mbist_fail_i,
          mbist_done_i,
          dma_busy_i,
          c2c_replay_active_i,
          c2c_link_up_i,
          all_halted_c,
          slice_halted_i
        };
        REG_FAULT_STATUS:   prdata_o = {20'd0, fault_sticky_q};
        REG_IRQ_ENABLE:     prdata_o = {16'd0, irq_enable_q};
        REG_IRQ_STATUS:     prdata_o = {16'd0, irq_status_q};
        REG_REALSYNC_CFG:   prdata_o = {realsync_adj_val_q, expected_flight_q};
        REG_REALSYNC_CTRL:  prdata_o = {31'd0, realsync_adj_pulse_q};
        REG_DROOP_CFG:      prdata_o = {3'd0, droop_prewarm_hint_q, droop_vdd_nom_q, droop_prewarm_tgt_q, droop_max_didt_q};
        REG_DROOP_THRESH:   prdata_o = {20'd0, droop_emerg_thresh_q};
        REG_DROOP_TELEM:    prdata_o = {droop_dummy_bleed_mask_i[3:0], droop_thermal_temp_c_i, droop_eff_current_i, droop_vdd_est_mv_i};
        REG_EFUSE_REPAIR_W: begin
          prdata_o = 32'd0;
          prdata_o[P_MEM_BANKS-1:0]    = repair_en_w_q;
          prdata_o[4 +: P_MEM_ADDR_W]  = repair_addr_w_q;
        end
        REG_EFUSE_REPAIR_E: begin
          prdata_o = 32'd0;
          prdata_o[P_MEM_BANKS-1:0]    = repair_en_e_q;
          prdata_o[4 +: P_MEM_ADDR_W]  = repair_addr_e_q;
        end
        REG_ERR_INJ_MASK_0: prdata_o = err_inj_lo_q;
        REG_ERR_INJ_MASK_1: prdata_o = err_inj_hi_q;
        REG_PERF_CYCLE_LO:  prdata_o = perf_cycle_q[31:0];
        REG_PERF_CYCLE_HI:  prdata_o = perf_cycle_q[63:32];
        REG_PERF_ACTIVE_CYC: prdata_o = perf_active_cyc_q;
        REG_ECC_SEC_CNT:    prdata_o = ecc_sec_cnt_q;
        REG_ECC_DED_CNT:    prdata_o = ecc_ded_cnt_q;
        REG_DROOP_DMA_CNT:  prdata_o = {dma_beats_transferred_i, droop_mitigated_events_i};
        REG_OBS_CTRL:       prdata_o = {25'd0, obs_stream_sel_q, obs_slice_sel_q};
        REG_VXM_TELEM:      prdata_o = {zero_skip_sum_c, vxm_reduce_max_i, vxm_reduce_sum_i};
        default: begin
          prdata_o  = 32'hDEAD_BEEF;
          pslverr_o = 1'b1;
        end
      endcase
    end
  end

  wire _unused_droop = &{1'b0, droop_dummy_bleed_mask_i[7:4]};

endmodule : groq_csr_ctrl

`endif // GROQ_CSR_CTRL_SV
