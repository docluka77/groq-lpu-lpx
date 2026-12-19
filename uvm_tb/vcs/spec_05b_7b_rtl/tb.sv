`timescale 1ns/1ps
`include "uvm_macros.svh"

module spec_05b_7b_rtl_top;
  import uvm_pkg::*;

  bit clk = 0;
  bit rst_n = 0;
  always #5 clk = ~clk;

  logic        valid_i = 1'b0;
  logic [23:0] parents_i = '0;
  logic [63:0] qprob_i = '0, pprob_i = '0, urand_i = '0, dtok_i = '0;
  logic [7:0]  bonus_i = '0;
  wire         valid_o;
  wire [7:0]   sel_tok, sel_logit, acc_mask;
  wire [127:0] sort_l, sort_t;
  wire [15:0]  nmask;
  wire [2:0]   best_leaf, acc_len, tot_emit, kv_adv;
  wire [39:0]  commit_toks;
  wire [31:0]  prng_o;

  groq_spec_decode_tree_sampler #(.P_LANES(16), .P_TREE_NODES(8)) u_dut (
    .clk                    (clk),
    .rst_n                  (rst_n),
    .valid_i                (valid_i),
    .op_mode_i              (2'd2),
    .logits_i               (128'd0),
    .token_ids_i            (128'd0),
    .top_k_i                (4'd4),
    .inv_temp_i             (8'd4),
    .top_p_thresh_i         (16'h0200),
    .rng_seed_step_i        (1'b0),
    .rng_threshold_i        (8'd0),
    .tree_parent_idx_i      (parents_i),
    .tree_draft_prob_i      (qprob_i),
    .tree_target_prob_i     (pprob_i),
    .tree_rand_u_i          (urand_i),
    .tree_draft_tok_i       (dtok_i),
    .bonus_tok_i            (bonus_i),
    .valid_o                (valid_o),
    .selected_token_o       (sel_tok),
    .selected_logit_o       (sel_logit),
    .sorted_logits_o        (sort_l),
    .sorted_tokens_o        (sort_t),
    .nucleus_mask_o         (nmask),
    .accepted_node_mask_o   (acc_mask),
    .best_leaf_idx_o        (best_leaf),
    .accepted_draft_len_o   (acc_len),
    .total_emitted_tokens_o (tot_emit),
    .committed_tokens_o     (commit_toks),
    .kv_ring_advance_o      (kv_adv),
    .prng_state_o           (prng_o)
  );

  class spec_05b_7b_test extends uvm_test;
    `uvm_component_utils(spec_05b_7b_test)
    function new(string name, uvm_component parent); super.new(name, parent); endfunction

    task run_phase(uvm_phase phase);
      string vec_file, out_file, kind;
      int fd, fo;
      logic [23:0] par;
      logic [63:0] qp, pp, ur, dt;
      logic [7:0] bn;
      int steps = 0, sum_new_toks = 0;
      phase.raise_objection(this);

      if (!$value$plusargs("VEC_FILE=%s", vec_file)) `uvm_fatal("CFG", "missing +VEC_FILE=")
      if (!$value$plusargs("OUT_FILE=%s", out_file)) `uvm_fatal("CFG", "missing +OUT_FILE=")

      repeat (4) @(negedge clk);
      rst_n = 1'b1;
      repeat (2) @(negedge clk);

      fd = $fopen(vec_file, "r");
      fo = $fopen(out_file, "w");
      if (fd == 0 || fo == 0) `uvm_fatal("IO", "failed opening spec vector files")

      while ($fscanf(fd, "%s %h %h %h %h %h %h", kind, par, qp, pp, ur, dt, bn) == 7) begin
        valid_i   = 1'b1;
        parents_i = par;
        qprob_i   = qp;
        pprob_i   = pp;
        urand_i   = ur;
        dtok_i    = dt;
        bonus_i   = bn;
        @(posedge clk); #1;
        if (!valid_o) `uvm_fatal("SPEC_LAT", "expected valid_o==1")
        $fwrite(fo, "%02h %0d %0d %0d %0d %010h\n", acc_mask, best_leaf, acc_len, tot_emit, kv_adv, commit_toks);
        // acc_len includes root node 0 (depth 1..4) -> new tokens appended = (acc_len - 1) draft + 1 bonus = acc_len!
        sum_new_toks += int'(acc_len);
        steps++;
        @(negedge clk);
        valid_i = 1'b0;
      end
      $fclose(fd); $fclose(fo);
      `uvm_info("NEW_UVM_PASS", $sformatf("real_05b_to_7b_spec_rtl steps=%0d total_new_toks=%0d mean_new_toks_per_step=%0.3f",
                steps, sum_new_toks, real'(sum_new_toks) / real'(steps > 0 ? steps : 1)), UVM_NONE)
      phase.drop_objection(this);
    endtask
  endclass

  initial run_test();
endmodule
