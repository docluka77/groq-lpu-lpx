`timescale 1ns/1ps
`include "uvm_macros.svh"

module turbo_top;
  import uvm_pkg::*;
  import groq_pkg::*;

`ifdef POOL_N
  localparam int N = `POOL_N;
`else
  localparam int N = 16;
`endif
  localparam int W = (N > 1) ? $clog2(N) : 1;

`ifdef FAST_II1_EN
  localparam bit FAST1 = 1;
`else
  localparam bit FAST1 = 0;
`endif
`ifdef SINGLE_PASS_EN
  localparam bit SPASS = 1;
`else
  localparam bit SPASS = 1;
`endif
`ifdef ACT_REUSE_EN
  localparam bit AREUSE = 1;
`else
  localparam bit AREUSE = 1;
`endif
`ifdef KV_UNROLL_N
  localparam int KVU = `KV_UNROLL_N;
`else
  localparam int KVU = 4;
`endif
`ifdef WEST_EJECT_EN
  localparam bit WEJECT = 1;
`else
  localparam bit WEJECT = 0;
`endif
  localparam int PIPE_COMMIT = WEJECT ? 17 : 26;
  localparam int PIPE_REPLY  = WEJECT ? 18 : 27;
`ifdef FAST_LAUNCH_EN
  localparam bit FLAUNCH = 1;
`else
  localparam bit FLAUNCH = 0;
`endif
`ifdef LOOKAHEAD2_EN
  localparam bit LA2 = 1;
`else
  localparam bit LA2 = 0;
`endif

  bit clk = 0, rst_n = 0, load = 0, take = 0, clean = 0;
  always #5 clk = ~clk;

  bit [N-1:0] req = '0, fresh = '0, feedback = '0;
  logic [N-1:0][8:0] token = '0;
  logic [14:0] addr = '0;
  logic [127:0] image = '0;
  wire [N-1:0] grant;
  wire [W-1:0] owner;
  wire valid, error;
  wire [8:0] pos, best;
  wire [3:0] blk;
  wire [31:0][31:0] logits;
  wire [7:0] fire, commit, crc;

  groq_decode_pool #(
    .N           (N),
    .W           (W),
    .ROLLING     (1),
    .EARLY_ISSUE (1),
    .DENSE       (1),
    .TAIL_LOAD   (1),
    .SINGLE_PASS (SPASS),
    .FAST_II1    (FAST1),
    .ACT_REUSE   (AREUSE),
    .KV_UNROLL   (KVU),
    .WEST_EJECT  (WEJECT),
    .FAST_LAUNCH (FLAUNCH),
    .LOOKAHEAD2  (LA2)
  ) dut (
    .clk          (clk),
    .rst_n        (rst_n),
    .load_i       (load),
    .stress_crc_i (!clean),
    .address_i    (addr),
    .image_i      (image),
    .request_i    (req),
    .restart_i    (fresh),
    .feedback_i   (feedback),
    .token_i      (token),
    .grant_o      (grant),
    .valid_o      (valid),
    .error_o      (error),
    .owner_o      (owner),
    .ready_i      (take),
    .position_o   (pos),
    .best_o       (best),
    .block_o      (blk),
    .logits_o     (logits),
    .fire_o       (fire),
    .commit_o     (commit),
    .crc_o        (crc)
  );

  int n[N], fd[N], id[N], blocknum[N], stage_count[N], checks[N];
  int quota[N], eligible_at[N], last_id[N], generation[N], at_pos[N];
  int cycle = 0, users = 1, steps = 32, goal = 0, total = 0;
  int issued = 0, retired = 0, stalls = 0, planes = 0, acks = 0, retries = 0;
  int fill_writes = 0, act_fills = 0, mxm_execs = 0, batches = 0, singles = 0;
  int prefetched = 0, replacements = 0;
  bit variable_load = 0, swap_users = 0, sparse_mix = 0;
  bit [N-1:0] busy = '0;
  int due[int], flip[int], tags[int];
  bit held = 0;
  logic [W + 4 + 9 + 1024 - 1 : 0] saved;
  string dir;

  // Per-lane bit-exact 46-stage checker (all 5,524 32-bit activations per token)
  for (genvar u = 0; u < N; u++) begin : checker_lane
    `define CORE dut.lane[u].decoder
    always @(posedge clk) if (rst_n && dut.active[u]) begin
      int s, width;
      logic [31:0] value, gold;
      s = `CORE.stage_o;
      if (s != 0 && (`CORE.token !== 9'(id[u]) || `CORE.position_o !== 9'(at_pos[u])))
        `uvm_fatal("TURBO_CTX", $sformatf("u=%0d tok/pos mismatch", u))
      if (s != 0) begin
        if (stage_count[u] >= 46 || s != (stage_count[u] == 45 ? 10 : (stage_count[u] % 9) + 1))
          `uvm_fatal("TURBO_STAGE", $sformatf("u=%0d wrong stage %0d", u, s))
        case (s)
          2, 3: width = 128;
          7:    width = 344;
          8:    width = 172;
          default: width = 64;
        endcase
        for (int j = 0; j < width; j++) begin
          case (s)
            1, 4, 6, 8, 10: value = `CORE.a[j];
            2, 3:           value = `CORE.qkv[j];
            5, 9:           value = `CORE.x[j];
            7:              value = `CORE.ff[j];
            default:        value = 'x;
          endcase
          if ($fscanf(fd[u], "%h", gold) != 1 || value !== gold)
            `uvm_fatal("TURBO_BITS", $sformatf("u=%0d p=%0d stage=%0d j=%0d got=%h want=%h", u, n[u], s, j, value, gold))
          checks[u]++;
        end
        stage_count[u]++;
      end
    end
    `undef CORE
  end

  // Zero-bank-conflict & MXM-execution hardware monitor across all 8 chips
  for (genvar c = 0; c < 8; c++) begin : chip_mon
    always @(posedge clk) if (rst_n) begin
      if (dut.engine.cluster.gen_chip[c].u_lpu.bank_conflict_err_o !== 2'b00)
        `uvm_fatal("TURBO_BANK_CONFLICT", $sformatf("chip=%0d cyc=%0d bank_conflict=%b",
                   c, cycle, dut.engine.cluster.gen_chip[c].u_lpu.bank_conflict_err_o))
      if (c == 0 && dut.engine.program_lane[0].mxm.mxm_op == MXM_SYSTOLIC_EXEC)
        mxm_execs++;
    end
  end

  always @(posedge clk) if (rst_n) begin
    cycle++;
    if (error !== 0 || $isunknown({grant, valid, fire, commit, crc}) || cycle > 60000000)
      `uvm_fatal("TURBO_STATUS", $sformatf("cyc=%0d phase=%0d tile=%0d mac=%b gather=%b",
                 cycle, dut.phase, dut.tile, dut.mac_fault, dut.sum_fault))
    if (|grant) begin
      if ((busy & grant) || grant !== req)
        `uvm_fatal("TURBO_GRANT", "overlapping or partial grant")
      $display("ADMIT mask=%016h cycle=%0d", 64'(grant), cycle);
      for (int s = 0; s < N; s++) if (grant[s]) begin
        if (n[s] >= quota[s] || cycle < eligible_at[s]) `uvm_fatal("TURBO_EARLY_ADMIT", "illegal admission")
        if (at_pos[s] >= 15 && (!feedback[s] || last_id[s] != id[s])) `uvm_fatal("TURBO_FB", "bad feedback token")
      end
      if (|busy) prefetched += $countones(grant);
      issued += $countones(grant);
      busy = busy | grant;
      for (int s = 0; s < N; s++) if (grant[s]) begin stage_count[s] = 0; blocknum[s] = 0; end
    end
    if (dut.launch_batch) begin
      $display("BATCH mask=%016h cycle=%0d", 64'(dut.next_active), cycle);
      batches++;
      if ($countones(dut.next_active) == 1) singles++;
    end
    if (dut.push && dut.fill_ready) begin
      fill_writes++;
      if (!dut.pending) act_fills++;
    end
    if (commit !== (due.exists(cycle) ? 8'hff : 8'h00) || crc !== (flip.exists(cycle) ? 8'hff : 8'h00))
      `uvm_fatal("TURBO_TIME", $sformatf("cyc=%0d commit=%h crc=%h", cycle, commit, crc))
    if (|fire) begin
      if (fire !== 8'hff || dut.tx >= 3 * $countones(dut.cohort))
        `uvm_fatal("TURBO_PAD", "partial or padded issue")
      due[cycle + PIPE_COMMIT] = 1;
      tags[cycle + PIPE_REPLY] = (int'(dut.serial) * 512) + (int'(dut.tx) / 3) * 4 + (int'(dut.tx) % 3);
      if (!clean && dut.tx == 1) flip[cycle + 12] = 1;
      planes++;
    end
    if (dut.response !== (tags.exists(cycle) ? 8'hff : 8'h00))
      `uvm_fatal("TURBO_RETURN", $sformatf("cyc=%0d missing or late response", cycle))
    if (|dut.response) begin
      for (int s = 0; s < 8; s++)
        if (dut.ret_tag[(s + 1) % 8] !== tags[cycle] || dut.source[(s + 1) % 8] !== 3'(s))
          `uvm_fatal("TURBO_ROUTE", "wrong origin or tag")
    end
    due.delete(cycle); flip.delete(cycle); tags.delete(cycle);
    if (|commit) acks++;
    if (|crc) retries++;

    if (held && (!valid || saved !== {owner, blk, best, logits}))
      `uvm_fatal("TURBO_HOLD", "output changed under stall")
    held = valid && !take;
    saved = {owner, blk, best, logits};
    if (held) stalls++;

    if (valid && take) begin
      int win;
      logic [1023:0] refrow;
      if (!busy[owner] || stage_count[owner] != 46 || at_pos[owner] != pos || blocknum[owner] != blk)
        `uvm_fatal("TURBO_ORDER", "early or reordered result")
      if ($fscanf(fd[owner], "%h %d", refrow, win) != 2 || logits !== refrow || best !== 9'(win))
        `uvm_fatal("TURBO_LOGITS", $sformatf("u=%0d blk=%0d score mismatch", owner, blk))
      blocknum[owner]++;
      if (blk == 15) begin
        $display("PREDICT user=%0d pos=%0d id=%0d cycle=%0d", owner, pos, best, cycle);
        $fflush();
        last_id[owner] = best;
        eligible_at[owner] = cycle + 1;
        if (variable_load && ((n[owner] + owner) % 7 == 3))
          eligible_at[owner] = cycle + 12000 + $urandom_range(8000);
        n[owner]++; retired++; busy[owner] = 0; at_pos[owner]++;
        if (swap_users && generation[owner] == 0 && n[owner] == (1 + owner % 3)) begin
          int alt;
          alt = (owner + 7) % users;
          generation[owner] = 1; at_pos[owner] = 0; replacements++;
          $fclose(fd[owner]);
          fd[owner] = $fopen($sformatf("%s/ref%0d.hex", dir, alt), "r");
          $display("REPLACE user=%0d ref=%0d cycle=%0d", owner, alt, cycle);
        end
        if (n[owner] < quota[owner] && $fscanf(fd[owner], "%d", id[owner]) != 1)
          `uvm_fatal("TURBO_EOF", "short reference file")
      end
    end
  end

  class turbo_test extends uvm_test;
    `uvm_component_utils(turbo_test)
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    task run_phase(uvm_phase phase);
      int f;
      phase.raise_objection(this);
      if (!$value$plusargs("DIR=%s", dir) || !$value$plusargs("USERS=%d", users))
        `uvm_fatal("TURBO_CFG", "missing +DIR or +USERS")
      if (!$value$plusargs("STEPS=%d", steps)) steps = 32;
      clean = $test$plusargs("CLEAN");
      variable_load = $test$plusargs("VARIABLE");
      swap_users = $test$plusargs("SWAP");
      sparse_mix = $test$plusargs("SPARSE");
      if (users < 1 || users > N || steps < 1 || steps > 512)
        `uvm_fatal("TURBO_CFG", "invalid users/steps")
      if (FAST1 && !clean)
        `uvm_fatal("TURBO_CFG", "FAST_II1 requires +CLEAN (replay-safe uses II=2)")

      f = $fopen({dir, "/image.hex"}, "r");
      for (int s = 0; s < users; s++) begin
        fd[s] = $fopen($sformatf("%s/ref%0d.hex", dir, s), "r");
        if (fd[s] == 0 || $fscanf(fd[s], "%d", id[s]) != 1)
          `uvm_fatal("TURBO_IO", $sformatf("failed opening ref%0d.hex", s))
      end

      repeat (5) @(negedge clk);
      rst_n = 1; load = 1;
      for (int i = 0; i < 28525; i++) begin
        addr = i;
        if ($fscanf(f, "%h", image) != 1) `uvm_fatal("TURBO_IO", "short image.hex")
        @(negedge clk);
      end
      load = 0;
      $fclose(f);

      goal = 0;
      for (int s = 0; s < N; s++) begin
        quota[s] = (s < users) ? (steps - (variable_load ? (s % 4) : 0)) : 0;
        goal += quota[s];
        eligible_at[s] = cycle + 1;
        if (variable_load && s > 0) eligible_at[s] += $urandom_range(12000);
        if (sparse_mix && (s % 2 == 1)) eligible_at[s] += 2500;
        if (s < users) $display("USER u=%0d quota=%0d first=%0d", s, quota[s], eligible_at[s]);
      end

      while (retired < goal) begin
        for (int s = 0; s < N; s++) begin
          req[s] = (s < users) && !busy[s] && (n[s] < quota[s]) && (cycle + 1 >= eligible_at[s]);
          fresh[s] = (at_pos[s] == 0);
          feedback[s] = (at_pos[s] >= 15);
          token[s] = feedback[s] ? 9'h1ff : id[s];
        end
        take = (cycle % 41 > 13) && ($urandom_range(3) != 0);
        @(negedge clk);
      end
      req = '0; take = 1;
      repeat (40) @(negedge clk);

      for (int s = 0; s < users; s++) begin
        if (n[s] != quota[s]) `uvm_fatal("TURBO_CNT", "wrong per-user retirement count")
        total += checks[s];
      end
      if (issued != retired || |busy || total != 5524 * retired || planes != 131 * retired * 3 || acks != planes)
        `uvm_fatal("TURBO_TOTAL", $sformatf("issued=%0d retired=%0d checks=%0d planes=%0d acks=%0d",
                   issued, retired, total, planes, acks))
      if (SPASS && mxm_execs != 131 * retired)
        `uvm_fatal("TURBO_SPASS", $sformatf("expected 1x MXM execs (%0d) got %0d", 131 * retired, mxm_execs))
      if (AREUSE && act_fills != 31 * retired)
        `uvm_fatal("TURBO_AREUSE", $sformatf("expected 31x act_fills (%0d) got %0d", 31 * retired, act_fills))

      `uvm_info("NEW_UVM_PASS", $sformatf(
        "N=%0d users=%0d requests=%0d retired=%0d batches=%0d singles=%0d checks=%0d transfers=%0d replay=%0d mxm_execs=%0d act_fills=%0d stalls=%0d cycles=%0d prefetched=%0d replacements=%0d",
        N, users, issued, retired, batches, singles, total, 8 * planes, 8 * retries,
        mxm_execs, act_fills, stalls, cycle, prefetched, replacements), UVM_NONE)
      phase.drop_objection(this);
    endtask
  endclass

  initial run_test();
endmodule
