// 16 logits, eight speculative nodes. Accept every clock, retire on edge N+10.
// Each stage carries a snapshot of the request. Only valid and architecturally
// visible state need reset; a flushed data register cannot retire.
module groq_spec_sampler_pipe #(
  parameter bit P_PIPELINE = 1'b1
) (
  input logic clk, rst_n, valid_i,
  input logic [1:0] op_mode_i,
  input logic [127:0] logits_i, token_ids_i,
  input logic [3:0] top_k_i,
  input logic [7:0] inv_temp_i,
  input logic [15:0] top_p_thresh_i,
  input logic rng_seed_step_i,
  input logic [7:0] rng_threshold_i,
  input logic [23:0] tree_parent_idx_i,
  input logic [63:0] tree_draft_prob_i, tree_target_prob_i, tree_rand_u_i, tree_draft_tok_i,
  input logic [7:0] bonus_tok_i,
  output logic valid_o,
  output logic [7:0] selected_token_o, selected_logit_o,
  output logic [127:0] sorted_logits_o, sorted_tokens_o,
  output logic [15:0] nucleus_mask_o,
  output logic [7:0] accepted_node_mask_o,
  output logic [2:0] best_leaf_idx_o, accepted_draft_len_o, total_emitted_tokens_o,
  output logic [39:0] committed_tokens_o,
  output logic [2:0] kv_ring_advance_o,
  output logic [31:0] prng_state_o
);
  if (!P_PIPELINE) begin : gen_legacy
    groq_spec_decode_tree_sampler u_legacy (.*);
  end else begin : gen_pipe
    localparam logic [31:0] SEED = 32'h9E37_79B9;
    typedef struct packed {
      logic [127:0] vals, ids;
      logic [1:0] mode;
      logic [3:0] k;
      logic [7:0] temp;
      logic [15:0] threshold;
      logic [7:0] random_byte;
      logic [31:0] state_after;
    } sample_t;

    logic [10:1] valid_q;
    sample_t req [0:10];
    logic [31:0] rng_q, rng_next;
    always_comb begin
      logic [31:0] x;
      x = rng_q ^ (rng_q << 13);
      x = x ^ (x >> 17);
      x = x ^ (x << 5);
      rng_next = rng_seed_step_i ? ((x == 0) ? SEED : x) : rng_q;
      req[0].vals = logits_i;
      req[0].ids = token_ids_i;
      req[0].mode = op_mode_i;
      req[0].k = top_k_i;
      req[0].temp = inv_temp_i;
      req[0].threshold = top_p_thresh_i;
      req[0].random_byte = rng_threshold_i ^ (rng_seed_step_i ? rng_q[7:0] : 8'd0);
      req[0].state_after = rng_next;
    end
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        rng_q <= SEED;
        valid_q <= '0;
      end else begin
        if (valid_i) rng_q <= rng_next;
        valid_q <= {valid_q[9:1], valid_i};
      end
    end

    // S1..5 preserve the reference compare-exchange order, including equal logits.
    for (genvar s = 0; s < 5; s++) begin : gen_sort
      logic [127:0] vals, ids;
      groq_bitonic_sort16 #(.FIRST_LAYER(2*s), .END_LAYER(2*s+2)) u_pair (
        .logits_i(req[s].vals), .token_ids_i(req[s].ids),
        .sorted_logits_o(vals), .sorted_tokens_o(ids)
      );
      always_ff @(posedge clk) begin
        req[s+1] <= {vals, ids, req[s].mode, req[s].k, req[s].temp,
                     req[s].threshold, req[s].random_byte, req[s].state_after};
      end
    end
    always_ff @(posedge clk) begin
      for (int i = 6; i <= 10; i++) req[i] <= req[i-1];
    end

    // S6. Sorted signed bytes have a nonnegative difference in [0,255].
    // Register the difference before multiplication to remove the path
    // from the highest-fanout sorted byte through the multiplier.
    // S7 clamps the weight. S8 computes four balanced prefix levels.
    logic [15:0][8:0] weights;
    logic [15:0][12:0] sums [8:10];
    for (genvar i = 0; i < 16; i++) begin : gen_weight
      logic [7:0] delta;
      logic [15:0] drop;
      always_ff @(posedge clk) delta <= req[5].vals[7:0] - req[5].vals[8*i +: 8];
      assign drop = delta * req[6].temp;
      always_ff @(posedge clk)
        weights[i] <= (drop >= 16'd255) ? 9'd1 : 9'd256 - drop[8:0];
    end
    always_ff @(posedge clk) begin : prefix
      logic [15:0][12:0] p;
      for (int i = 0; i < 16; i++) p[i] = {4'd0, weights[i]};
      for (int level = 0; level < 4; level++)
        for (int i = 15; i >= (1 << level); i--)
          p[i] = p[i] + p[i-(1 << level)];
      sums[8] <= p;
      sums[9] <= sums[8];
      sums[10] <= sums[9];
    end

    // S9. The nucleus is a nonempty prefix. Select its last included sum.
    logic [15:0] mask [9:10];
    logic [12:0] mass;
    always_ff @(posedge clk) begin : nucleus
      logic [16:0] take;
      logic [12:0] last;
      take = 17'd1;
      for (int i = 1; i < 16; i++)
        take[i] = ((req[8].k == 0) || (4'(i) < req[8].k)) &&
                  ({3'd0,sums[8][i-1]} < req[8].threshold);
      last = '0;
      for (int i = 0; i < 16; i++)
        last |= sums[8][i] & {13{take[i] && !take[i+1]}};
      mass <= last;
      mask[9] <= take[15:0];
      mask[10] <= mask[9];
    end
    // S10. Random is in [0,255], so target is strictly below mass.
    logic [12:0] target;
    always_ff @(posedge clk)
      target <= 13'((21'(mass) * req[9].random_byte) >> 8);

    // S11. Strictly positive weights make the cumulative sums increasing.
    // The first crossing selects exactly one entry, including on ties at
    // a bin boundary. Parallel compares avoid a priority encoder and mux.
    logic [7:0] sampled_token, sampled_logit;
    always_comb begin : draw
      logic [16:0] above;
      above = '0;
      sampled_token = '0;
      sampled_logit = '0;
      for (int i = 0; i < 16; i++) begin
        above[i+1] = sums[10][i] > target;
        if (above[i+1] && !above[i]) begin
          sampled_token |= req[10].ids[8*i +: 8];
          sampled_logit |= req[10].vals[8*i +: 8];
        end
      end
    end

    // Tree S1..5 runs alongside sorting. Build a little-endian token path
    // while validating each parent. A rejected path cannot win arbitration.
    typedef struct packed {
      logic [7:0][2:0] parent, depth;
      logic [7:0][7:0] tok, prob;
      logic [7:0][31:0] path;
      logic [7:0] accept, live;
      logic [7:0] bonus;
    } tree_t;
    tree_t tree [1:5];
    wire unused_root = &{1'b0,tree_rand_u_i[7:0],tree_draft_prob_i[7:0]};
    always_ff @(posedge clk) begin : local_tests
      tree_t t;
      t = '0;
      t.parent = tree_parent_idx_i;
      t.tok = tree_draft_tok_i;
      t.prob = tree_target_prob_i;
      t.bonus = bonus_tok_i;
      t.live[0] = 1'b1;
      t.depth[0] = 3'd1;
      t.path[0] = {24'd0,tree_draft_tok_i[7:0]};
      for (int d = 1; d < 8; d++) begin
        logic [15:0] product;
        product = tree_rand_u_i[8*d +: 8] * tree_draft_prob_i[8*d +: 8];
        t.accept[d] = {t.prob[d],8'd0} >= product;
      end
      tree[1] <= t;
    end
    for (genvar s = 1; s < 5; s++) begin : gen_path
      localparam int LAST = s == 4 ? 7 : 2*s;
      always_ff @(posedge clk) begin : extend_path
        tree_t t;
        t = tree[s];
        for (int d = 2*s-1; d <= LAST; d++) begin
          logic [2:0] parent;
          parent = t.parent[d];
          if (parent < 3'(d) && t.live[parent] && t.depth[parent] < 4 && t.accept[d]) begin
            t.live[d] = 1'b1;
            t.depth[d] = t.depth[parent] + 3'd1;
            t.path[d] = t.path[parent] | (32'(t.tok[d]) << (8*t.depth[parent]));
          end
        end
        tree[s+1] <= t;
      end
    end

    // S6..7. Unsigned maximum of {depth, probability, inverted index}
    // selects the lowest index on ties. Invalid nodes have depth zero.
    typedef struct packed {
      logic [2:0] depth;
      logic [7:0] prob;
      logic [2:0] inv_idx;
    } key_t;
    key_t pairs [0:3];
    key_t winner;
    tree_t finalists [6:7];
    always_ff @(posedge clk) begin : select_leaf
      key_t a, b;
      for (int i = 0; i < 4; i++) begin
        a = {tree[5].depth[2*i], tree[5].prob[2*i], ~3'(2*i)};
        b = {tree[5].depth[2*i+1], tree[5].prob[2*i+1], ~3'(2*i+1)};
        pairs[i] <= a > b ? a : b;
      end
      a = pairs[0] > pairs[1] ? pairs[0] : pairs[1];
      b = pairs[2] > pairs[3] ? pairs[2] : pairs[3];
      winner <= a > b ? a : b;
      finalists[6] <= tree[5];
      finalists[7] <= finalists[6];
    end
    typedef struct packed {
      logic [7:0] live, tok, prob;
      logic [2:0] idx, depth;
      logic [39:0] tokens;
    } commit_t;
    commit_t result [8:10];
    always_ff @(posedge clk) begin : align_commit
      logic [2:0] idx;
      idx = ~winner.inv_idx;
      result[8].live <= finalists[7].live;
      result[8].tok <= finalists[7].tok[idx];
      result[8].prob <= winner.prob;
      result[8].idx <= idx;
      result[8].depth <= winner.depth;
      result[8].tokens <= {8'd0,finalists[7].path[idx]} |
                          (40'(finalists[7].bonus) << (8*winner.depth));
      result[9] <= result[8];
      result[10] <= result[9];
    end

    // S11. Hold all payload outputs through bubbles, including the retired PRNG.
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        valid_o <= 1'b0;
        selected_token_o <= '0;
        selected_logit_o <= '0;
        sorted_logits_o <= '0;
        sorted_tokens_o <= '0;
        nucleus_mask_o <= 16'd1;
        accepted_node_mask_o <= 8'd1;
        best_leaf_idx_o <= '0;
        accepted_draft_len_o <= 3'd1;
        total_emitted_tokens_o <= 3'd2;
        committed_tokens_o <= '0;
        kv_ring_advance_o <= 3'd1;
        prng_state_o <= SEED;
      end else begin
        valid_o <= valid_q[10];
        if (valid_q[10]) begin
          case (req[10].mode)
            2'd1: begin
              selected_token_o <= sampled_token;
              selected_logit_o <= sampled_logit;
            end
            2'd2: begin
              selected_token_o <= result[10].tok;
              selected_logit_o <= result[10].prob;
            end
            default: begin
              selected_token_o <= req[10].ids[7:0];
              selected_logit_o <= req[10].vals[7:0];
            end
          endcase
          sorted_logits_o <= req[10].vals;
          sorted_tokens_o <= req[10].ids;
          nucleus_mask_o <= mask[10];
          accepted_node_mask_o <= result[10].live;
          best_leaf_idx_o <= result[10].idx;
          accepted_draft_len_o <= result[10].depth;
          total_emitted_tokens_o <= result[10].depth + 3'd1;
          committed_tokens_o <= result[10].tokens;
          kv_ring_advance_o <= result[10].depth;
          prng_state_o <= req[10].state_after;
        end
      end
    end
  end
endmodule
