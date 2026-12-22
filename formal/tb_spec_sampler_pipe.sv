// Cycle-by-cycle differential simulation, including output hold during bubbles.
`timescale 1ns/1ps
module tb_spec_sampler_pipe;
  logic clk = 0, rst_n = 0, valid_i, rng_seed_step_i;
  logic [1:0] op_mode_i;
  logic [127:0] logits_i, token_ids_i;
  logic [3:0] top_k_i;
  logic [7:0] inv_temp_i, rng_threshold_i, bonus_tok_i;
  logic [15:0] top_p_thresh_i;
  logic [23:0] tree_parent_idx_i;
  logic [63:0] tree_draft_prob_i, tree_target_prob_i, tree_rand_u_i, tree_draft_tok_i;
  typedef struct packed {
    logic valid;
    logic [7:0] token, logit;
    logic [127:0] vals, ids;
    logic [15:0] mask;
    logic [7:0] live;
    logic [2:0] leaf, depth, emitted;
    logic [39:0] committed;
    logic [2:0] advance;
    logic [31:0] rng;
  } response_t;
  wire response_t gold, dut, bypass;
  response_t history [0:10];
  int issued, retired, flushed, bubbles, pending, checks;
  always #5 clk = ~clk;
`define CONNECTIONS(o) \
    .valid_o(o.valid), .selected_token_o(o.token), .selected_logit_o(o.logit), \
    .sorted_logits_o(o.vals), .sorted_tokens_o(o.ids), .nucleus_mask_o(o.mask), \
    .accepted_node_mask_o(o.live), .best_leaf_idx_o(o.leaf), \
    .accepted_draft_len_o(o.depth), .total_emitted_tokens_o(o.emitted), \
    .committed_tokens_o(o.committed), .kv_ring_advance_o(o.advance), .prng_state_o(o.rng), .*
  groq_spec_decode_tree_sampler u_gold (`CONNECTIONS(gold));
  groq_spec_sampler_pipe u_pipe (`CONNECTIONS(dut));
  groq_spec_sampler_pipe #(.P_PIPELINE(0)) u_bypass (`CONNECTIONS(bypass));
`undef CONNECTIONS

  initial begin
    valid_i = 0;
    repeat (2) @(negedge clk);
    for (int cycle = 0; cycle < 20012; cycle++) begin
      rst_n = !(cycle == 0 || cycle == 4097 || cycle == 8192 || cycle == 8193 || cycle == 17321);
      valid_i = cycle < 20000 && (cycle < 4097 || $urandom_range(3) != 0);
      op_mode_i = 2'(cycle);
      logits_i = {$urandom,$urandom,$urandom,$urandom};
      token_ids_i = {$urandom,$urandom,$urandom,$urandom};
      top_k_i = 4'($urandom);
      inv_temp_i = 8'($urandom);
      top_p_thresh_i = 16'($urandom_range(4096));
      rng_seed_step_i = 1'($urandom);
      rng_threshold_i = 8'($urandom);
      tree_parent_idx_i = 24'($urandom);
      tree_draft_prob_i = {$urandom,$urandom};
      tree_target_prob_i = {$urandom,$urandom};
      tree_rand_u_i = {$urandom,$urandom};
      tree_draft_tok_i = {$urandom,$urandom};
      bonus_tok_i = 8'($urandom);
      if (cycle % 3 == 0)
        for (int d = 1; d < 8; d++) tree_parent_idx_i[3*d +: 3] = 3'($urandom_range(d-1));
      case (cycle % 13)
        0: begin logits_i = '0; top_k_i = 0; top_p_thresh_i = '1; rng_threshold_i = '1; rng_seed_step_i = 0; end
        1: begin logits_i = {8{16'h807f}}; inv_temp_i = '1; top_p_thresh_i = 0; end
        2: begin tree_target_prob_i = '1; tree_parent_idx_i = {3'd6,3'd5,3'd4,3'd3,3'd2,3'd1,3'd0,3'd0}; end
        3: begin tree_draft_prob_i = '0; tree_target_prob_i = '0; tree_parent_idx_i = '0; end
        4: begin top_k_i = 1; inv_temp_i = 0; top_p_thresh_i = 256; end
        5: begin tree_target_prob_i = {8{8'd1}}; tree_draft_prob_i = {8{8'd2}}; tree_rand_u_i = {8{8'd128}}; end
        default: ;
      endcase
      @(negedge clk);
      if ($isunknown(gold) || bypass !== gold)
        $fatal(1,"invalid reference or legacy bypass at cycle %0d",cycle);
      if (!rst_n) begin
        flushed += pending;
        pending = 0;
        for (int i = 0; i <= 10; i++) history[i] = gold;
      end else begin
        for (int i = 10; i > 0; i--) history[i] = history[i-1];
        history[0] = gold;
        if (valid_i) begin issued++; pending++; end
        else bubbles++;
        if (dut.valid) begin retired++; pending--; end
      end
      if (dut !== history[10])
        $fatal(1,"cycle=%0d expected=%h actual=%h",cycle,history[10],dut);
      checks++;
    end
    if (pending != 0 || issued != retired+flushed || flushed == 0 || bubbles == 0)
      $fatal(1,"transaction accounting failure");
    $display("SAMPLER_PIPE_PASS checks=%0d issued=%0d retired=%0d flushed=%0d bubbles=%0d",
             checks,issued,retired,flushed,bubbles);
    $finish;
  end
endmodule
