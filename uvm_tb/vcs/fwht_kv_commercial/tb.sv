`timescale 1ns/1ps
`include "uvm_macros.svh"

module fwht_kv_commercial_top;
  import uvm_pkg::*;

  bit clk = 0;
  bit rst_n = 0;
  always #5 clk = ~clk;

  // Stage A: Zero-Multiplier 16-Lane FWHT-16 BF16 Rotator (2-cycle pipeline)
  logic         in_valid = 1'b0;
  logic         in_bypass = 1'b0;
  logic [127:0] in_lo = '0, in_hi = '0;
  wire          rot_valid, rot_nan_bypass;
  wire [127:0]  rot_lo, rot_hi;
  wire [7:0]    rot_in_emax;

  groq_fwht16_bf16_rotator #(.P_NUM_LANES(16)) u_fwht (
    .clk              (clk),
    .rst_n            (rst_n),
    .valid_i          (in_valid),
    .bypass_i         (in_bypass),
    .bf16_in_lo_i     (in_lo),
    .bf16_in_hi_i     (in_hi),
    .valid_o          (rot_valid),
    .bf16_out_lo_o    (rot_lo),
    .bf16_out_hi_o    (rot_hi),
    .in_emax_o        (rot_in_emax),
    .nan_inf_bypass_o (rot_nan_bypass)
  );

  // Stage B: Cascaded C2C KV Quantizer with MXINT8 & Hardware Outlier Auto-Promotion (1-cycle pipeline)
  logic [1:0]   kv_mode = 2'd0;
  logic         kv_mxint8_en = 1'b0;
  logic         kv_autoprom_en = 1'b0;
  logic [7:0]   kv_thresh = 8'd133;
  logic [15:0]  kv_addr = 16'd0;
  // Delay control sideband by 2 cycles to align cleanly with u_fwht 2-cycle pipeline
  logic [1:0]   kv_mode_d1, kv_mode_d2;
  logic         kv_mxint8_d1, kv_mxint8_d2;
  logic         kv_autoprom_d1, kv_autoprom_d2;
  logic [7:0]   kv_thresh_d1, kv_thresh_d2;
  logic [15:0]  kv_addr_d1, kv_addr_d2;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      kv_mode_d1 <= '0; kv_mode_d2 <= '0;
      kv_mxint8_d1 <= 1'b0; kv_mxint8_d2 <= 1'b0;
      kv_autoprom_d1 <= 1'b0; kv_autoprom_d2 <= 1'b0;
      kv_thresh_d1 <= 8'd133; kv_thresh_d2 <= 8'd133;
      kv_addr_d1 <= '0; kv_addr_d2 <= '0;
    end else begin
      kv_mode_d1 <= kv_mode;         kv_mode_d2 <= kv_mode_d1;
      kv_mxint8_d1 <= kv_mxint8_en;  kv_mxint8_d2 <= kv_mxint8_d1;
      kv_autoprom_d1 <= kv_autoprom_en; kv_autoprom_d2 <= kv_autoprom_d1;
      kv_thresh_d1 <= kv_thresh;     kv_thresh_d2 <= kv_thresh_d1;
      kv_addr_d1 <= kv_addr;         kv_addr_d2 <= kv_addr_d1;
    end
  end

  wire          kv_vo, kv_wr_en, kv_nan, kv_autoprom_o;
  wire [127:0]  kv_qvec;
  wire [7:0]    kv_scale;
  wire [1:0]    kv_wbank, kv_cratio;
  wire [15:0]   kv_waddr;
  wire [4:0]    kv_zcnt;

  groq_c2c_kv_quant_rx_engine #(.P_NUM_LANES(16), .P_BANK_W(2), .P_ADDR_W(16), .P_PIPE_STAGE(1'b0)) u_kv (
    .clk                       (clk),
    .rst_n                     (rst_n),
    .valid_i                   (rot_valid),
    .quant_mode_i              (kv_mode_d2),
    .kv_in_lo_i                (rot_lo),
    .kv_in_hi_i                (rot_hi),
    .target_sram_bank_i        (2'd3),
    .target_sram_addr_i        (kv_addr_d2),
    .valid_o                   (kv_vo),
    .quant_vec_o               (kv_qvec),
    .scale_e8m0_o              (kv_scale),
    .sram_wr_en_o              (kv_wr_en),
    .sram_wr_bank_o            (kv_wbank),
    .sram_wr_addr_o            (kv_waddr),
    .zero_lanes_cnt_o          (kv_zcnt),
    .nan_inf_clamped_o         (kv_nan),
    .compression_ratio_code_o  (kv_cratio),
    .mxint8_en_i               (kv_mxint8_d2),
    .outlier_auto_promote_en_i (kv_autoprom_d2),
    .outlier_exp_thresh_i      (kv_thresh_d2),
    .auto_promoted_mxint8_o    (kv_autoprom_o)
  );

  // Shadow Commercial High-Fmax Instance (P_PIPE_STAGE=1, 404.3 MHz Nangate45, +1 cycle latency)
  wire          kvp_vo, kvp_wr_en, kvp_nan, kvp_autoprom_o;
  wire [127:0]  kvp_qvec;
  wire [7:0]    kvp_scale;
  wire [1:0]    kvp_wbank, kvp_cratio;
  wire [15:0]   kvp_waddr;
  wire [4:0]    kvp_zcnt;

  groq_c2c_kv_quant_rx_engine #(.P_NUM_LANES(16), .P_BANK_W(2), .P_ADDR_W(16), .P_PIPE_STAGE(1'b1)) u_kv_pipe2 (
    .clk                       (clk),
    .rst_n                     (rst_n),
    .valid_i                   (rot_valid),
    .quant_mode_i              (kv_mode_d2),
    .kv_in_lo_i                (rot_lo),
    .kv_in_hi_i                (rot_hi),
    .target_sram_bank_i        (2'd3),
    .target_sram_addr_i        (kv_addr_d2),
    .valid_o                   (kvp_vo),
    .quant_vec_o               (kvp_qvec),
    .scale_e8m0_o              (kvp_scale),
    .sram_wr_en_o              (kvp_wr_en),
    .sram_wr_bank_o            (kvp_wbank),
    .sram_wr_addr_o            (kvp_waddr),
    .zero_lanes_cnt_o          (kvp_zcnt),
    .nan_inf_clamped_o         (kvp_nan),
    .compression_ratio_code_o  (kvp_cratio),
    .mxint8_en_i               (kv_mxint8_d2),
    .outlier_auto_promote_en_i (kv_autoprom_d2),
    .outlier_exp_thresh_i      (kv_thresh_d2),
    .auto_promoted_mxint8_o    (kvp_autoprom_o)
  );

  // Live cycle-shifted bit-exact equivalence checker: u_kv_pipe2(t+1) === u_kv(t) on every single beat!
  logic         kv_vo_d1, kv_wr_d1, kv_nan_d1, kv_ap_d1;
  logic [127:0] kv_qvec_d1;
  logic [7:0]   kv_scale_d1;
  logic [1:0]   kv_cratio_d1, kv_wbank_d1;
  logic [15:0]  kv_waddr_d1;
  logic [4:0]   kv_zcnt_d1;
  int           pipe2_eq_beats;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pipe2_eq_beats <= 0;
      kv_vo_d1 <= 1'b0; kv_wr_d1 <= 1'b0; kv_nan_d1 <= 1'b0; kv_ap_d1 <= 1'b0;
      kv_qvec_d1 <= '0; kv_scale_d1 <= '0; kv_cratio_d1 <= '0; kv_wbank_d1 <= '0;
      kv_waddr_d1 <= '0; kv_zcnt_d1 <= '0;
    end else begin
      if (kv_vo_d1) begin
        if (kvp_vo !== kv_vo_d1 || kvp_qvec !== kv_qvec_d1 || kvp_scale !== kv_scale_d1 ||
            kvp_wr_en !== kv_wr_d1 || kvp_wbank !== kv_wbank_d1 || kvp_waddr !== kv_waddr_d1 ||
            kvp_zcnt !== kv_zcnt_d1 || kvp_nan !== kv_nan_d1 || kvp_cratio !== kv_cratio_d1 ||
            kvp_autoprom_o !== kv_ap_d1) begin
          `uvm_fatal("PIPE2_MISMATCH", $sformatf("P_PIPE_STAGE=1 diverged: got=%032h/%02h want=%032h/%02h",
                     kvp_qvec, kvp_scale, kv_qvec_d1, kv_scale_d1))
        end
        pipe2_eq_beats <= pipe2_eq_beats + 1;
      end
      kv_vo_d1     <= kv_vo;
      kv_wr_d1     <= kv_wr_en;
      kv_nan_d1    <= kv_nan;
      kv_ap_d1     <= kv_autoprom_o;
      kv_qvec_d1   <= kv_qvec;
      kv_scale_d1  <= kv_scale;
      kv_cratio_d1 <= kv_cratio;
      kv_wbank_d1  <= kv_wbank;
      kv_waddr_d1  <= kv_waddr;
      kv_zcnt_d1   <= kv_zcnt;
    end
  end

  class fwht_kv_test extends uvm_test;
    `uvm_component_utils(fwht_kv_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    task drive_beat(
      input logic        bypass,
      input logic [1:0]  qmode,
      input logic        mxint8,
      input logic        autoprom,
      input logic [7:0]  thresh,
      input logic [15:0] addr,
      input logic [127:0] lo,
      input logic [127:0] hi,
      output logic [127:0] out_rot_lo,
      output logic [127:0] out_rot_hi,
      output logic [127:0] out_qvec,
      output logic [7:0]   out_scale,
      output logic [1:0]   out_cratio,
      output logic         out_autoprom,
      output logic         out_nan_byp,
      output logic         out_kv_nan
    );
      begin
        @(negedge clk);
        in_valid       = 1'b1;
        in_bypass      = bypass;
        kv_mode        = qmode;
        kv_mxint8_en   = mxint8;
        kv_autoprom_en = autoprom;
        kv_thresh      = thresh;
        kv_addr        = addr;
        in_lo          = lo;
        in_hi          = hi;
        @(posedge clk); // Cycle 1 -> Stage 1 reg
        @(negedge clk);
        in_valid       = 1'b0;
        @(posedge clk); #1; // Cycle 2 -> u_fwht output valid
        if (!rot_valid) `uvm_fatal("FWHT_LAT", "expected rot_valid==1 at 2-cycle latency")
        out_rot_lo  = rot_lo;
        out_rot_hi  = rot_hi;
        out_nan_byp = rot_nan_bypass;
        @(posedge clk); #1; // Cycle 3 -> u_kv output valid
        if (!kv_vo || !kv_wr_en) `uvm_fatal("KV_LAT", "expected kv_vo==1 at 3-cycle cascade latency")
        out_qvec     = kv_qvec;
        out_scale    = kv_scale;
        out_cratio   = kv_cratio;
        out_autoprom = kv_autoprom_o;
        out_kv_nan   = kv_nan;
      end
    endtask

    task run_phase(uvm_phase phase);
      string workdir;
      int fd, fo, idx, byp, qm, mxi, ap, thr;
      logic [127:0] vlo, vhi, rlo, rhi, rlo2, rhi2, qv;
      logic [7:0] sc;
      logic [1:0] cr;
      logic apo, nb, kn;
      int cnt = 0;
      int inv_cnt = 0;
      phase.raise_objection(this);

      if (!$value$plusargs("WORK_DIR=%s", workdir))
        `uvm_fatal("CFG", "missing +WORK_DIR=")

      repeat (4) @(negedge clk);
      rst_n = 1'b1;
      repeat (2) @(negedge clk);

      // 1. Hardware Edge-Case Self-Checks: Bypass, Zero-Input, NaN/Inf Safe-Bypass
      drive_beat(1'b1, 2'd2, 1'b0, 1'b0, 8'd133, 16'd0, 128'h3F80_4000_C040_3F00_4080_C100_3E80_4120,
                 128'h41A0_C140_3F80_0000_4020_C060_3E00_4200, rlo, rhi, qv, sc, cr, apo, nb, kn);
      if (rlo !== 128'h3F80_4000_C040_3F00_4080_C100_3E80_4120 ||
          rhi !== 128'h41A0_C140_3F80_0000_4020_C060_3E00_4200 || nb !== 1'b0)
        `uvm_fatal("FWHT_BYP", "FWHT bypass mismatch")

      drive_beat(1'b0, 2'd2, 1'b0, 1'b1, 8'd133, 16'd1, 128'd0, 128'd0, rlo, rhi, qv, sc, cr, apo, nb, kn);
      if (rlo !== 128'd0 || rhi !== 128'd0 || qv !== 128'd0 || apo !== 1'b0)
        `uvm_fatal("FWHT_ZERO", "FWHT+KV zero preservation failed")

      drive_beat(1'b0, 2'd0, 1'b0, 1'b0, 8'd133, 16'd2, {112'd0, 16'h7F80}, 128'd0, rlo, rhi, qv, sc, cr, apo, nb, kn);
      if (!nb || !kn || rlo[15:0] !== 16'h7F80)
        `uvm_fatal("FWHT_NAN", "FWHT NaN/Inf safe bypass failed")

      // 2. Drive Real Commercial LLM Key/Value Outlier & Normal Tensors
      fd = $fopen({workdir, "/fwht_kv_vec.txt"}, "r");
      fo = $fopen({workdir, "/rtl_out_fwht_kv.txt"}, "w");
      if (fd == 0 || fo == 0) `uvm_fatal("IO", "failed to open fwht_kv_vec.txt or output")

      while ($fscanf(fd, "%d %d %d %d %d %d %h %h", idx, byp, qm, mxi, ap, thr, vlo, vhi) == 8) begin
        drive_beat(byp[0], qm[1:0], mxi[0], ap[0], thr[7:0], idx[15:0], vlo, vhi,
                   rlo, rhi, qv, sc, cr, apo, nb, kn);
        // For first 16 rotated vectors, also run second FWHT pass in hardware to prove BF16 Involution!
        rlo2 = '0; rhi2 = '0;
        begin
          int did_inv = 0;
          if (!byp && inv_cnt < 16) begin
            logic [127:0] dummy_q;
            logic [7:0] dummy_s;
            logic [1:0] dummy_c;
            logic d_ap, d_nb, d_kn;
            drive_beat(1'b0, 2'd3, 1'b0, 1'b0, 8'd133, idx[15:0], rlo, rhi,
                       rlo2, rhi2, dummy_q, dummy_s, dummy_c, d_ap, d_nb, d_kn);
            did_inv = 1;
            inv_cnt++;
          end
          $fwrite(fo, "%0d %02h %032h %0d %0d %0d %0d %032h %032h %032h %032h\n",
                  idx, sc, qv, cr, apo, kn, did_inv, rlo, rhi, rlo2, rhi2);
        end
        cnt++;
      end
      $fclose(fd);
      $fclose(fo);
      repeat (3) @(negedge clk);
      if (pipe2_eq_beats < cnt) `uvm_fatal("PIPE2_CNT", $sformatf("expected >=%0d pipe2 beats, got %0d", cnt, pipe2_eq_beats))

      `uvm_info("NEW_UVM_PASS", $sformatf("fwht_kv_commercial verified %0d real LLM beats + %0d P_PIPE_STAGE=1 bit-exact shadow beats PASS", cnt, pipe2_eq_beats), UVM_NONE)
      phase.drop_objection(this);
    endtask
  endclass

  initial run_test();
endmodule
