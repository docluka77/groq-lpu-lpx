`timescale 1ns/1ps
`include "groq_pkg.sv"

// Formal proof harness for production APB3 CSR Control Plane (rtl/groq_csr_ctrl.sv)
// Proves:
//   1. CHIP_ID is strictly immutable (0x47525133 "GRQ3") on every read
//   2. Illegal CSR addresses deterministically assert pslverr_o and return 0xDEAD_BEEF
//   3. soft_rst_o and icu_enable_o are mutually exclusive (glitch-free execution gating)
//   4. Sticky FAULT_STATUS never drops an active fault bit unless explicitly W1C-cleared
//      and a newly arriving fault always latches even during simultaneous W1C write
//   5. IRQ output strictly equals |(irq_status & irq_enable) with zero spurious triggers
module csr_ctrl_formal (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        psel_i,
  input  logic        penable_i,
  input  logic        pwrite_i,
  input  logic [11:0] paddr_i,
  input  logic [31:0] pwdata_i,
  input  logic [7:0]  slice_halted_i,
  input  logic        dma_done_irq_i,
  input  logic        dma_parity_err_i,
  input  logic        mbist_done_i,
  input  logic        mbist_fail_i,
  input  logic        droop_emerg_throttle_i,
  input  logic [1:0]  ecc_single_err_i,
  input  logic [1:0]  ecc_double_err_i,
  input  logic [1:0]  bank_conflict_err_i,
  input  logic        collision_sticky_i,
  input  logic        realsync_drift_fault_i,
  input  logic        nim_crc_err_i,
  input  logic        pcs_crc16_err_i,
  input  logic        pcs_sync_err_i,
  input  logic        imem_oob_fault_i
);
  logic [31:0] prdata_o;
  logic        pready_o, pslverr_o, irq_o;
  logic        soft_rst_o, icu_enable_o;

  groq_csr_ctrl dut (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .psel_i                   (psel_i),
    .penable_i                (penable_i),
    .pwrite_i                 (pwrite_i),
    .paddr_i                  (paddr_i),
    .pwdata_i                 (pwdata_i),
    .prdata_o                 (prdata_o),
    .pready_o                 (pready_o),
    .pslverr_o                (pslverr_o),
    .irq_o                    (irq_o),
    .soft_rst_o               (soft_rst_o),
    .icu_enable_o             (icu_enable_o),
    .local_chip_id_o          (),
    .c2c_link_enable_o        (),
    .c2c_scramble_en_o        (),
    .droop_enable_o           (),
    .mbist_en_o               (),
    .mem_err_inject_en_o      (),
    .mem_sleep_n_o            (),
    .expected_flight_cycles_o (),
    .realsync_ext_adj_en_o    (),
    .realsync_ext_adj_val_o   (),
    .droop_max_didt_step_o    (),
    .droop_prewarm_target_o   (),
    .droop_prewarm_hint_o     (),
    .droop_vdd_nominal_mv_o   (),
    .droop_emerg_thresh_mv_o  (),
    .bank_repair_en_w_o       (),
    .bank_repair_addr_w_o     (),
    .bank_repair_en_e_o       (),
    .bank_repair_addr_e_o     (),
    .mem_err_inject_mask_o    (),
    .obs_slice_sel_o          (),
    .obs_stream_sel_o         (),
    .slice_halted_i           (slice_halted_i),
    .c2c_link_up_i            (1'b1),
    .c2c_replay_active_i      (1'b0),
    .dma_busy_i               (1'b0),
    .dma_done_irq_i           (dma_done_irq_i),
    .dma_parity_err_i         (dma_parity_err_i),
    .dma_completed_desc_cnt_i (8'd0),
    .dma_beats_transferred_i  (16'd0),
    .mbist_done_i             (mbist_done_i),
    .mbist_fail_i             (mbist_fail_i),
    .droop_emerg_throttle_i   (droop_emerg_throttle_i),
    .droop_vdd_est_mv_i       (12'd850),
    .droop_eff_current_i      (8'd16),
    .droop_thermal_temp_c_i   (8'd45),
    .droop_dummy_bleed_mask_i (8'd0),
    .droop_mitigated_events_i (16'd0),
    .ecc_single_err_i         (ecc_single_err_i),
    .ecc_double_err_i         (ecc_double_err_i),
    .bank_conflict_err_i      (bank_conflict_err_i),
    .collision_sticky_i       (collision_sticky_i),
    .realsync_drift_fault_i   (realsync_drift_fault_i),
    .nim_crc_err_i            (nim_crc_err_i),
    .pcs_crc16_err_i          (pcs_crc16_err_i),
    .pcs_sync_err_i           (pcs_sync_err_i),
    .imem_oob_fault_i         (imem_oob_fault_i),
    .vxm_reduce_sum_i         (16'sd0),
    .vxm_reduce_max_i         (8'sd0),
    .zero_skip_count_w_i      (5'd0),
    .zero_skip_count_e_i      (5'd0)
  );

  logic        f_init_done = 1'b0;
  always @(posedge clk) f_init_done <= 1'b1;
  always_comb if (!f_init_done) assume (!rst_n);

  logic        f_past_valid;
  logic        f_prev_rst_n;
  logic [11:0] f_prev_fault_live;
  logic [11:0] f_prev_fault_sticky;
  logic        f_prev_w1c_fault;

  wire [11:0] f_fault_live = {
    mbist_fail_i, imem_oob_fault_i, droop_emerg_throttle_i, dma_parity_err_i,
    pcs_sync_err_i, pcs_crc16_err_i, nim_crc_err_i, realsync_drift_fault_i,
    collision_sticky_i, (|bank_conflict_err_i), (|ecc_double_err_i), (|ecc_single_err_i)
  };

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      f_past_valid        <= 1'b0;
      f_prev_rst_n        <= 1'b0;
      f_prev_fault_live   <= 12'd0;
      f_prev_fault_sticky <= 12'd0;
      f_prev_w1c_fault    <= 1'b0;
    end else begin
      f_past_valid        <= 1'b1;
      f_prev_rst_n        <= rst_n;
      f_prev_fault_live   <= f_fault_live;
      f_prev_fault_sticky <= dut.fault_sticky_q;
      f_prev_w1c_fault    <= psel_i && penable_i && pwrite_i && (paddr_i == 12'h010);
    end
  end

  always @(posedge clk) begin
    if (rst_n) begin
      // Theorem 1: APB always ready & CHIP_ID strictly immutable
      assert (pready_o == 1'b1);
      if (psel_i && !pwrite_i && (paddr_i == 12'h000)) begin
        assert (!pslverr_o && prdata_o == 32'h4752_5133);
      end
      // Theorem 2: Illegal decode deterministically raises pslverr_o + 0xDEAD_BEEF
      if (psel_i && !pwrite_i && (paddr_i > 12'h060)) begin
        assert (pslverr_o && prdata_o == 32'hDEAD_BEEF);
      end
      // Theorem 3: soft_rst_o and icu_enable_o are mutually exclusive
      assert (!(soft_rst_o && icu_enable_o));
      // Theorem 4: IRQ strictly matches masked pending interrupts
      assert (irq_o == (|(dut.irq_status_q & dut.irq_enable_q)));
      // Theorem 5: Sticky fault preservation & live fault capture priority over W1C
      if (f_past_valid && f_prev_rst_n) begin
        assert ((dut.fault_sticky_q & f_prev_fault_live) == f_prev_fault_live);
        if (!f_prev_w1c_fault) begin
          assert ((dut.fault_sticky_q & f_prev_fault_sticky) == f_prev_fault_sticky);
        end
      end
    end
  end
endmodule
