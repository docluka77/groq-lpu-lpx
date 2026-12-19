`timescale 1ns/1ps
`include "uvm_macros.svh"

module llm_accel_engines_top;
  import uvm_pkg::*;
  import groq_pkg::*;

  bit clk = 0;
  bit rst_n = 0;
  always #5 clk = ~clk;

  // ---- 1. Multi-Precision 16x16 Systolic MXM (INT8 + FP8_E4M3 + W16A16 Q8.8) ----
  logic [3:0]   mxm_op = MXM_NOP;
  logic [3:0]   mxm_prec = PREC_INT8;
  logic [3:0]   mxm_wrow = 4'd0;
  logic         mxm_act_v = 1'b0, mxm_wt_v = 1'b0, mxm_clr = 1'b0;
  logic [127:0] mxm_act_d = '0, mxm_wt_d = '0;
  wire          mxm_out_v, mxm_bank_o;
  wire [15:0]   mxm_zmask_o;
  wire [4:0]    mxm_zcnt_o;
  wire [127:0]  mxm_out_d;
  wire [511:0]  mxm_acc_o;

  groq_mxm_slice #(
    .P_ENABLE_FP8 (1'b1),
    .P_ENABLE_FP16(1'b1)
  ) u_mxm (
    .clk                   (clk),
    .rst_n                 (rst_n),
    .mxm_op_i              (mxm_op),
    .prec_mode_i           (mxm_prec),
    .weight_row_idx_i      (mxm_wrow),
    .act_zero_gate_en_i    (1'b1),
    .accum_clear_i         (mxm_clr),
    .accum_preload_en_i    (1'b0),
    .bg_wt_load_en_i       (1'b0),
    .bg_wt_row_idx_i       (4'd0),
    .bg_wt_data_i          ('0),
    .stream_act_valid_i    (mxm_act_v),
    .stream_act_data_i     (mxm_act_d),
    .stream_wt_valid_i     (mxm_wt_v),
    .stream_wt_data_i      (mxm_wt_d),
    .accum_preload_data_i  ('0),
    .active_bank_o         (mxm_bank_o),
    .zero_skip_gate_mask_o (mxm_zmask_o),
    .zero_skip_count_o     (mxm_zcnt_o),
    .out_valid_o           (mxm_out_v),
    .stream_out_data_o     (mxm_out_d),
    .accum_vec_o           (mxm_acc_o)
  );

  // ---- 2. Groq 3 LPX Microscaling Dot Engine (INT8/MXFP8-E4M3/E5M2/NVFP4/W4A8/E4M3-Scale) ----
  logic         dot_v = 1'b0, dot_zskip = 1'b1, dot_acc_en = 1'b0, dot_acc_clr = 1'b0;
  logic [2:0]   dot_mode = 3'd0;
  logic [7:0]   dot_as = 8'd127, dot_ws = 8'd127;
  logic [127:0] dot_a = '0, dot_w = '0;
  wire          dot_vo, dot_bzero, dot_nan;
  wire signed [31:0] dot_unacc, dot_acc;
  wire [31:0]   dot_fp32;
  wire [5:0]    dot_zlanes;

  groq_mxfp8_nvfp4_dot_engine #(.P_LANES(16)) u_dot (
    .clk                  (clk),
    .rst_n                (rst_n),
    .valid_i              (dot_v),
    .mode_i               (dot_mode),
    .zero_skip_en_i       (dot_zskip),
    .accum_en_i           (dot_acc_en),
    .accum_clear_i        (dot_acc_clr),
    .act_scale_e8m0_i     (dot_as),
    .wt_scale_e8m0_i      (dot_ws),
    .act_stream_i         (dot_a),
    .wt_stream_i          (dot_w),
    .valid_o              (dot_vo),
    .unaccum_dot_o        (dot_unacc),
    .dot_accum_o          (dot_acc),
    .dot_fp32_o           (dot_fp32),
    .zero_skip_lanes_o    (dot_zlanes),
    .block_zero_skipped_o (dot_bzero),
    .nan_inf_flag_o       (dot_nan)
  );

  // ---- 3. NVLink-C2C KV-Cache On-the-Fly Microscaling Quantizer ----
  logic         kv_v = 1'b0, kv_mxint8 = 1'b0;
  logic [1:0]   kv_mode = 2'd0;
  logic [127:0] kv_lo = '0, kv_hi = '0;
  logic [15:0]  kv_addr = 16'd0;
  wire          kv_vo, kv_wr_en, kv_nan;
  wire [127:0]  kv_qvec;
  wire [7:0]    kv_scale;
  wire [1:0]    kv_wbank, kv_cratio;
  wire [15:0]   kv_waddr;
  wire [4:0]    kv_zcnt;

  groq_c2c_kv_quant_rx_engine #(.P_NUM_LANES(16), .P_BANK_W(2), .P_ADDR_W(16)) u_kv (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .valid_i                  (kv_v),
    .quant_mode_i             (kv_mode),
    .kv_in_lo_i               (kv_lo),
    .kv_in_hi_i               (kv_hi),
    .target_sram_bank_i       (2'd3),
    .target_sram_addr_i       (kv_addr),
    .valid_o                  (kv_vo),
    .quant_vec_o              (kv_qvec),
    .scale_e8m0_o             (kv_scale),
    .sram_wr_en_o             (kv_wr_en),
    .sram_wr_bank_o           (kv_wbank),
    .sram_wr_addr_o           (kv_waddr),
    .zero_lanes_cnt_o         (kv_zcnt),
    .nan_inf_clamped_o        (kv_nan),
    .compression_ratio_code_o (kv_cratio),
    .mxint8_en_i              (kv_mxint8)
  );

  // ---- 4. Speculative Decode 8-Node Tree Verifier & Bitonic Top-K/P Sampler ----
  logic         sp_v = 1'b0, sp_rng_step = 1'b0;
  logic [1:0]   sp_mode = 2'd0;
  logic [127:0] sp_logits = '0, sp_toks = '0;
  logic [3:0]   sp_topk = 4'd4;
  logic [7:0]   sp_invt = 8'd4, sp_rng_u = 8'd0, sp_bonus = 8'd0;
  logic [15:0]  sp_topp = 16'h0200;
  logic [23:0]  sp_parents = '0;
  logic [63:0]  sp_qprob = '0, sp_pprob = '0, sp_urand = '0, sp_dtok = '0;
  wire          sp_vo;
  wire [7:0]    sp_sel_tok, sp_sel_logit, sp_acc_mask;
  wire [127:0]  sp_sort_l, sp_sort_t;
  wire [15:0]   sp_nmask;
  wire [2:0]    sp_best_leaf, sp_acc_len, sp_tot_emit, sp_kv_adv;
  wire [39:0]   sp_commit;
  wire [31:0]   sp_prng;

  groq_spec_decode_tree_sampler #(.P_LANES(16), .P_TREE_NODES(8)) u_spec (
    .clk                    (clk),
    .rst_n                  (rst_n),
    .valid_i                (sp_v),
    .op_mode_i              (sp_mode),
    .logits_i               (sp_logits),
    .token_ids_i            (sp_toks),
    .top_k_i                (sp_topk),
    .inv_temp_i             (sp_invt),
    .top_p_thresh_i         (sp_topp),
    .rng_seed_step_i        (sp_rng_step),
    .rng_threshold_i        (sp_rng_u),
    .tree_parent_idx_i      (sp_parents),
    .tree_draft_prob_i      (sp_qprob),
    .tree_target_prob_i     (sp_pprob),
    .tree_rand_u_i          (sp_urand),
    .tree_draft_tok_i       (sp_dtok),
    .bonus_tok_i            (sp_bonus),
    .valid_o                (sp_vo),
    .selected_token_o       (sp_sel_tok),
    .selected_logit_o       (sp_sel_logit),
    .sorted_logits_o        (sp_sort_l),
    .sorted_tokens_o        (sp_sort_t),
    .nucleus_mask_o         (sp_nmask),
    .accepted_node_mask_o   (sp_acc_mask),
    .best_leaf_idx_o        (sp_best_leaf),
    .accepted_draft_len_o   (sp_acc_len),
    .total_emitted_tokens_o (sp_tot_emit),
    .committed_tokens_o     (sp_commit),
    .kv_ring_advance_o      (sp_kv_adv),
    .prng_state_o           (sp_prng)
  );

  class llm_accel_test extends uvm_test;
    `uvm_component_utils(llm_accel_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    task run_phase(uvm_phase phase);
      string workdir, kind;
      int fd, fo, prec, row, mode_i, tok_i, topk, invt;
      logic [127:0] v0, v1;
      logic [7:0] b0, b1, b2;
      logic [15:0] topp;
      logic [23:0] par;
      logic [63:0] qp, pp, ur, dt;
      int mxm_cnt = 0, dot_cnt = 0, kv_cnt = 0, sp_cnt = 0;
      phase.raise_objection(this);

      if (!$value$plusargs("WORK_DIR=%s", workdir))
        `uvm_fatal("CFG", "missing +WORK_DIR=")

      repeat (4) @(negedge clk);
      rst_n = 1'b1;
      repeat (2) @(negedge clk);

      // ==== TRACK 1: Multi-Precision MXM ====
      fd = $fopen({workdir, "/mxm_multiprec_vec.txt"}, "r");
      fo = $fopen({workdir, "/rtl_out_mxm.txt"}, "w");
      if (fd == 0 || fo == 0) `uvm_fatal("IO", "mxm file open fail")
      while ($fscanf(fd, "%s", kind) == 1) begin
        if (kind == "W") begin
          void'($fscanf(fd, "%d %d %h", prec, row, v0));
          mxm_op = MXM_LOAD_WEIGHT_B0; mxm_prec = prec[3:0]; mxm_wrow = row[3:0];
          mxm_wt_v = 1'b1; mxm_wt_d = v0; mxm_act_v = 1'b0; mxm_clr = 1'b0;
          @(negedge clk);
          mxm_op = MXM_NOP; mxm_wt_v = 1'b0;
        end else if (kind == "A") begin
          void'($fscanf(fd, "%d %h", prec, v0));
          mxm_op = MXM_ACCUM_CLEAR; mxm_prec = prec[3:0]; mxm_clr = 1'b1; mxm_act_v = 1'b0;
          @(negedge clk);
          mxm_op = MXM_SYSTOLIC_EXEC; mxm_prec = prec[3:0]; mxm_clr = 1'b0;
          mxm_act_v = 1'b1; mxm_act_d = v0;
          @(posedge clk); #1;
          // Capture zero-skip count on active cycle
          begin
            int zc = int'(mxm_zcnt_o);
            @(negedge clk);
            mxm_op = MXM_NOP; mxm_act_v = 1'b0;
            @(posedge clk); #1; // 2-cycle deterministic pipeline latency
            if (!mxm_out_v) `uvm_fatal("MXM_LAT", "expected mxm_out_v==1 at latency 2")
            $fwrite(fo, "%0d %0d", prec, zc);
            for (int c = 0; c < 16; c++) $fwrite(fo, " %0d", $signed(mxm_acc_o[c*32 +: 32]));
            $fwrite(fo, "\n");
            mxm_cnt++;
          end
          @(negedge clk);
        end
      end
      $fclose(fd); $fclose(fo);

      // ==== TRACK 2: Microscaling Dot Engine (6 Modes + Edge Guard) ====
      fd = $fopen({workdir, "/dot_microscale_vec.txt"}, "r");
      fo = $fopen({workdir, "/rtl_out_dot.txt"}, "w");
      if (fd == 0 || fo == 0) `uvm_fatal("IO", "dot file open fail")
      while ($fscanf(fd, "%s %d %h %h %h %h", kind, mode_i, b0, b1, v0, v1) == 6) begin
        dot_v = 1'b1; dot_mode = mode_i[2:0]; dot_as = b0; dot_ws = b1;
        dot_a = v0; dot_w = v1; dot_zskip = 1'b1; dot_acc_en = 1'b0; dot_acc_clr = 1'b0;
        @(negedge clk);
        dot_v = 1'b0;
        @(posedge clk); #1; // 2-cycle deterministic pipeline latency
        if (!dot_vo) `uvm_fatal("DOT_LAT", "expected dot_vo==1 at latency 2")
        $fwrite(fo, "%0d %0d %08h %0d %0d %0d\n", mode_i, dot_unacc, dot_fp32, dot_zlanes, dot_bzero, dot_nan);
        dot_cnt++;
        @(negedge clk);
      end
      // Safety edge checks: block-zero skip + E4M3 NaN -> Canonical QNaN
      dot_v = 1'b1; dot_mode = 3'd3; dot_as = 8'h00; dot_ws = 8'd127; dot_a = {32{4'h7}}; dot_w = {32{4'h7}};
      @(negedge clk); dot_v = 1'b0; @(posedge clk); #1;
      if (!dot_bzero || dot_unacc !== 32'sd0 || dot_zlanes !== 6'd32) `uvm_fatal("DOT_ZSKIP", "block zero-skip failed")
      @(negedge clk);
      dot_v = 1'b1; dot_mode = 3'd1; dot_as = 8'd127; dot_ws = 8'd127; dot_a = {120'd0, 8'h7F}; dot_w = {16{8'h38}};
      @(negedge clk); dot_v = 1'b0; @(posedge clk); #1;
      if (!dot_nan || dot_fp32 !== 32'h7FC0_0000) `uvm_fatal("DOT_NAN", "MXFP8 NaN canonical QNaN failed")
      @(negedge clk);
      $fclose(fd); $fclose(fo);

      // ==== TRACK 3: KV-Cache Disagg On-the-Fly Quantizer ====
      fd = $fopen({workdir, "/kv_quant_vec.txt"}, "r");
      fo = $fopen({workdir, "/rtl_out_kv.txt"}, "w");
      if (fd == 0 || fo == 0) `uvm_fatal("IO", "kv file open fail")
      while ($fscanf(fd, "%s %d %d %h %h", kind, mode_i, tok_i, v0, v1) == 5) begin
        kv_v = 1'b1; kv_mode = mode_i[1:0]; kv_mxint8 = mode_i[2]; kv_addr = tok_i[15:0]; kv_lo = v0; kv_hi = v1;
        @(posedge clk); #1;
        if (!kv_vo || !kv_wr_en) `uvm_fatal("KV_LAT", "expected kv_vo==1 at 1-cycle latency")
        $fwrite(fo, "%0d %0d %02h %032h %0d %0d %0d\n", mode_i, tok_i, kv_scale, kv_qvec, kv_cratio, kv_zcnt, kv_nan);
        kv_cnt++;
        @(negedge clk);
        kv_v = 1'b0; kv_mxint8 = 1'b0;
      end
      // Safety edge check: BF16 Inf/NaN clamp (0x7F80)
      kv_v = 1'b1; kv_mode = 2'd0; kv_mxint8 = 1'b0; kv_lo = {112'd0, 16'h7F80}; kv_hi = '0;
      @(posedge clk); #1;
      if (!kv_nan || kv_qvec[7:0] !== 8'h77) `uvm_fatal("KV_NAN", "KV NaN/Inf clamping failed")
      @(negedge clk); kv_v = 1'b0;
      $fclose(fd); $fclose(fo);

      // ==== TRACK 4: Bitonic Top-K/P Sampler & 8-Node Speculative Tree Verifier ====
      fd = $fopen({workdir, "/spec_sampler_vec.txt"}, "r");
      fo = $fopen({workdir, "/rtl_out_sampler.txt"}, "w");
      if (fd == 0 || fo == 0) `uvm_fatal("IO", "sampler file open fail")
      while ($fscanf(fd, "%s", kind) == 1) begin
        if (kind == "S") begin
          void'($fscanf(fd, "%d %d %d %h %h %h %h", mode_i, topk, invt, topp, b0, v0, v1));
          sp_v = 1'b1; sp_mode = mode_i[1:0]; sp_topk = topk[3:0]; sp_invt = invt[7:0];
          sp_topp = topp; sp_rng_u = b0; sp_rng_step = 1'b0; sp_logits = v0; sp_toks = v1;
          @(posedge clk); #1;
          if (!sp_vo) `uvm_fatal("SP_LAT", "expected sp_vo==1")
          // Check strict Bitonic descending sort across all 16 lanes!
          for (int k = 0; k < 15; k++) begin
            if ($signed(sp_sort_l[8*k +: 8]) < $signed(sp_sort_l[8*(k+1) +: 8]))
              `uvm_fatal("BITONIC", $sformatf("unsorted lane %0d: %0d < %0d", k, $signed(sp_sort_l[8*k +: 8]), $signed(sp_sort_l[8*(k+1) +: 8])))
          end
          $fwrite(fo, "S %0d %02h %0d %04h %032h\n", mode_i, sp_sel_tok, $signed(sp_sel_logit), sp_nmask, sp_sort_t);
          sp_cnt++;
          @(negedge clk); sp_v = 1'b0;
        end else if (kind == "T") begin
          void'($fscanf(fd, "%h %h %h %h %h %h", par, qp, pp, ur, dt, b2));
          sp_v = 1'b1; sp_mode = 2'd2; sp_parents = par; sp_qprob = qp; sp_pprob = pp;
          sp_urand = ur; sp_dtok = dt; sp_bonus = b2;
          @(posedge clk); #1;
          if (!sp_vo) `uvm_fatal("SP_TREE_LAT", "expected sp_vo==1")
          $fwrite(fo, "T %02h %0d %0d %0d %0d %010h\n", sp_acc_mask, sp_best_leaf, sp_acc_len, sp_tot_emit, sp_kv_adv, sp_commit);
          sp_cnt++;
          @(negedge clk); sp_v = 1'b0;
        end
      end
      $fclose(fd); $fclose(fo);

      `uvm_info("NEW_UVM_PASS", $sformatf("llm_accel_engines PASSED: mxm=%0d dot=%0d kv=%0d sampler=%0d", mxm_cnt, dot_cnt, kv_cnt, sp_cnt), UVM_LOW)
      phase.drop_objection(this);
    endtask
  endclass

  initial run_test();
endmodule
