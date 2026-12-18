`timescale 1ns/1ps
`include "uvm_macros.svh"

// Hardened 8-Chip Dragonfly Cluster Stress Suite:
// Exercises sustained multi-source hotspot contention, all 4 routing modes
// (Crossbar, Bidir Ring E/W, UGAL Adaptive non-minimal c^4, MoE Butterfly XOR),
// burst CRC-16 corruption & Go-Back-N replay under plesiochronous link delay,
// link retrain recovery, elastic overflow fault detection, and deadlock watchdog.
// Verifies EVERY accepted transaction for exact data, exact destination, exact
// RealSync release cycle, and unique retirement.
module cluster_stress_top;
  import uvm_pkg::*;
  import groq_pkg::*;

  bit clk = 0, rst_n = 0;
  always #5 clk = ~clk;

  logic [7:0] chip_icu_en = '0;
  logic [7:0][NUM_SLICES-1:0][VLIW_INSTR_BITS-1:0] bundle = '0;
  logic [15:0] global_cycle = 16'd0;
  logic [1:0] route_mode = 2'b00;
  logic ring_west = 1'b0;
  logic [7:0] cong_mask = 8'h00;
  logic [2:0] bstage = 3'd0;
  logic pcs_en = 1'b1, scram_en = 1'b1, ts1 = 1'b1, ts2 = 1'b1, deskew = 1'b1, retrain = 1'b0;
  logic [7:0] link_delay = 8'h00;
  logic [15:0] exp_flight = 16'd6;
  logic [7:0] crc_inj = 8'h00;
  logic [15:0] crc_mask = 16'h0001;

  wire [7:0] link_up, crc16_err, rs_err, ecc_s, ecc_d, c2c_tx, deskew_rel;
  wire [7:0][2:0] routed_dst;
  wire [7:0][127:0] nim_rx_data;
  wire [7:0] sink_valid, readback_valid;
  wire [7:0][127:0] readback_data;
  wire local_ready;
  logic local_write = 1'b0;
  logic [5:0] local_row = 6'd0;
  logic [7:0][127:0] local_data = '0;

  groq_dragonfly_8chip_cluster #(
    .P_NUM_CHIPS  (8),
    .P_LOCAL_FILL (1),
    .P_SNAPSHOT   (0)
  ) dut (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .chip_icu_enable_i        (chip_icu_en),
    .chip_imem_vliw_bundle_i  (bundle),
    .chip_pc_slice_o          (),
    .chip_slice_halted_o      (),
    .global_cycle_i           (global_cycle),
    .dma_target_chip_i        (3'd0),
    .dma_bcast_all_chips_i    (1'b0),
    .dma_vliw_sram_busy_i     (1'b0),
    .dma_desc_push_valid_i    (1'b0),
    .dma_desc_push_data_i     ('0),
    .dma_desc_push_ready_o    (),
    .dma_payload_valid_i      (1'b0),
    .dma_payload_data_i       ('0),
    .dma_payload_parity_i     ('0),
    .dma_payload_ready_o      (),
    .dma_busy_o               (),
    .dma_window_stall_o       (),
    .dma_parity_err_o         (),
    .dma_done_irq_o           (),
    .dma_completed_desc_cnt_o (),
    .dma_beats_transferred_o  (),
    .cluster_route_mode_i     (route_mode),
    .ring_dir_west_i          (ring_west),
    .congestion_mask_i        (cong_mask),
    .butterfly_stage_i        (bstage),
    .pcs_link_enable_i        (pcs_en),
    .pcs_scramble_en_i        (scram_en),
    .pcs_rx_ts1_seen_i        (ts1),
    .pcs_rx_ts2_seen_i        (ts2),
    .pcs_deskew_done_i        (deskew),
    .pcs_retrain_req_i        (retrain),
    .link_delay_en_i          (link_delay),
    .expected_flight_cycles_i (exp_flight),
    .pcs_err_inject_en_i      (crc_inj),
    .pcs_err_inject_mask_i    (crc_mask),
    .mem_err_inject_en_i      ('0),
    .mem_err_inject_mask_i    ('0),
    .cluster_all_halted_o     (),
    .cluster_any_barrier_o    (),
    .cluster_pcs_link_up_o    (link_up),
    .cluster_crc16_err_o      (crc16_err),
    .cluster_realsync_err_o   (rs_err),
    .cluster_ecc_single_err_o (ecc_s),
    .cluster_ecc_double_err_o (ecc_d),
    .cluster_c2c_tx_valid_o   (c2c_tx),
    .cluster_deskew_release_o (deskew_rel),
    .cluster_routed_dst_o     (routed_dst),
    .cluster_nim_rx_data_o    (nim_rx_data),
    .cluster_sink_valid_o     (sink_valid),
    .cluster_readback_valid_o (readback_valid),
    .cluster_readback_data_o  (readback_data),
    .local_write_i            (local_write),
    .local_ready_o            (local_ready),
    .local_row_i              (local_row),
    .local_data_i             (local_data),
    .local_bank_i             (2'd0)
  );

  // Per-transaction strict scoreboard
  typedef struct {
    int        src_chip;
    int        dst_chip;
    int        exp_release_cyc;
    logic [127:0] payload;
    bit        retired;
  } txn_t;

  txn_t expected_q[8][$];
  int cyc = 0;
  int total_sent = 0, total_retired = 0, total_crc_events = 0, total_contention_cycles = 0;
  bit expect_fault_window = 0;
  int fault_events_seen = 0;

  function automatic logic [2:0] oracle_route(
    input logic [2:0] src, input logic [2:0] req_d,
    input logic [1:0] mode, input logic rwest, input logic cong, input logic [2:0] bs
  );
    case (mode)
      2'b00: oracle_route = req_d;
      2'b01: oracle_route = rwest ? (src + 3'd7) : (src + 3'd1);
      2'b10: oracle_route = (cong && (src != req_d)) ? (src ^ 3'd4) : req_d;
      2'b11: oracle_route = src ^ bs;
      default: oracle_route = req_d;
    endcase
  endfunction

  // Genvar probe fanout for per-chip elastic buffer & NIM deskew observation
  wire [7:0][2:0]   obs_pending_cnt;
  wire [7:0][127:0] obs_rel_data;
  wire [7:0][15:0]  obs_rel_ts;
  for (genvar gc = 0; gc < 8; gc++) begin : gen_obs
    assign obs_pending_cnt[gc] = dut.gen_chip[gc].u_pending.count;
    assign obs_rel_data[gc]    = dut.gen_chip[gc].u_lpu.u_nim.deskew_released_data;
    assign obs_rel_ts[gc]      = dut.gen_chip[gc].u_lpu.u_nim.realsync_aligned_time_i;
  end

  // Track every TX and every deskew release with exact data, cycle, destination & unique retirement
  always @(posedge clk) if (rst_n) begin
    cyc++;
    global_cycle <= global_cycle + 16'd1;

    if (!expect_fault_window && (|rs_err || |ecc_d)) begin
      `uvm_fatal("STRESS_FAULT", $sformatf("unexpected fault cyc=%0d rs_err=%b ecc_d=%b", cyc, rs_err, ecc_d))
    end
    if (expect_fault_window && (|rs_err)) fault_events_seen++;

    for (int c = 0; c < 8; c++) begin
      if (crc16_err[c]) begin
        total_crc_events++;
        // Corrupted frame MUST NEVER release to LPU RX!
        if (dut.lpu_rx_valid[c])
          `uvm_fatal("STRESS_CRC_LEAK", $sformatf("corrupt frame leaked on chip %0d cyc=%0d", c, cyc))
      end
      if (obs_pending_cnt[c] > 0) total_contention_cycles++;

      // Record accepted C2C TX at exact hardware send cycle
      if (c2c_tx[c] && !expect_fault_window) begin
        txn_t tx;
        logic [2:0] want_d;
        want_d = oracle_route(3'(c), dut.lpu_tx_dst[c][2:0], route_mode, ring_west, cong_mask[c], bstage);
        if (routed_dst[c] !== want_d)
          `uvm_fatal("STRESS_ROUTE", $sformatf("chip=%0d cyc=%0d got_dst=%0d want_dst=%0d", c, cyc, routed_dst[c], want_d))
        tx.src_chip = c;
        tx.dst_chip = int'(want_d);
        tx.exp_release_cyc = int'(dut.lpu_tx_ts[c]) + int'(exp_flight);
        tx.payload = dut.lpu_tx_data[c];
        tx.retired = 0;
        expected_q[want_d].push_back(tx);
        total_sent++;
      end

      // Verify exact RealSync deskew release: exact data, exact destination, exact cycle, unique retirement!
      if (deskew_rel[c] && !expect_fault_window) begin
        int found = -1;
        logic [127:0] rel_data;
        logic [15:0]  rel_ts;
        rel_data = obs_rel_data[c];
        rel_ts   = obs_rel_ts[c];
        for (int idx = 0; idx < expected_q[c].size(); idx++) begin
          if (expected_q[c][idx].payload === rel_data &&
              expected_q[c][idx].exp_release_cyc == int'(rel_ts)) begin
            found = idx;
            break;
          end
        end
        if (found < 0) begin
          `uvm_fatal("STRESS_RETIRE", $sformatf("unmatched/corrupt/late release chip=%0d cyc=%0d ts=%0d data=%032h pending=%0d",
                     c, cyc, rel_ts, rel_data, expected_q[c].size()))
        end
        expected_q[c].delete(found);
        total_retired++;
      end
    end
  end

  class stress_test extends uvm_test;
    `uvm_component_utils(stress_test)
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    // Drive a synchronized 1-beat send from selected source chips with unique tagged payloads
    task send_wave(
      input logic [7:0] src_mask,
      input logic [7:0][2:0] dst_arr,
      input int wave_id,
      input logic [7:0] inject_crc_mask
    );
      groq_vliw_instr_t mem_r, nim_s;
      logic [7:0][127:0] payloads;
      int row_slot;
      begin
        row_slot = wave_id % 32;
        // Preload unique payloads into West SRAM row_slot while ICU is idle
        chip_icu_en = 8'h00;
        bundle = '0;
        for (int c = 0; c < 8; c++) begin
          payloads[c] = {32'(wave_id), 32'(c), 32'(dst_arr[c]), 32'hA500_0000 ^ (32'(wave_id) * 32'h0101_0101)};
        end
        local_write = 1'b1;
        local_row   = row_slot[5:0];
        local_data  = payloads;
        @(negedge clk);
        local_write = 1'b0;

        // Enable ICU: cycle 0 = MEM_W READ_WEST (dst=0, arrives NIM at cycle 2!)
        // Cycle 2 = NIM_SEND (src=16 -> W0)
        chip_icu_en = 8'hFF;
        bundle = '0;
        for (int c = 0; c < 8; c++) if (src_mask[c]) begin
          mem_r = '0;
          mem_r.target_slice  = SLICE_MEM_W;
          mem_r.mem_op        = MEM_READ_WEST;
          mem_r.mem_base_addr = 16'(row_slot);
          mem_r.dst_stream    = 5'd0;
          mem_r.dst_dir_west  = 1'b1;
          bundle[c][SLICE_MEM_W] = mem_r;
        end
        @(negedge clk);
        bundle = '0;
        @(negedge clk);
        // Cycle 2: flit has arrived at Hop 0 (SLICE_NIM) on West stream 0 (sid=16)
        for (int c = 0; c < 8; c++) if (src_mask[c]) begin
          nim_s = '0;
          nim_s.target_slice = SLICE_NIM;
          nim_s.nim_op       = NIM_SEND;
          nim_s.src_stream_a = 5'd16;
          nim_s.imm16        = {13'd0, dst_arr[c]};
          bundle[c][SLICE_NIM] = nim_s;
        end
        @(negedge clk);
        bundle = '0;
        // c2c_tx_valid asserts on this cycle; apply optional CRC injection here
        crc_inj = inject_crc_mask;
        @(negedge clk);
        crc_inj = 8'h00;
        // Wait for RealSync release + replay drain
        repeat (10) @(negedge clk);
        chip_icu_en = 8'h00;
      end
    endtask

    // Sustained multi-source switch contention burst with distinct RealSync release cycles!
    // Uses heterogeneous link delay (even chips delayed 1 cycle, odd chips undelayed):
    //   - Even chip fires at T   (arrives at 8x8 switch at T+1, RealSync target = T+8)
    //   - Odd  chip fires at T+1 (arrives at 8x8 switch at T+1, RealSync target = T+9)
    // Both collide at the SAME switch cycle T+1 targeting dst_target!
    // Winner enters NIM immediately; loser buffers in groq_switch_elastic (obs_pending_cnt > 0)
    // and enters NIM at T+2. Both release at their exact distinct RealSync cycles (T+8, T+9)!
    // Also exercises a 3-way switch pile-up by injecting CRC replay on chip 0 while chips 1&2 send!
    task run_hotspot_burst(input int dst_target, input int num_waves, input int base_id);
      groq_vliw_instr_t mem_r, nim_s;
      logic [7:0][127:0] payloads;
      begin
        chip_icu_en = 8'h00;
        bundle = '0;
        for (int w = 0; w < num_waves; w++) begin
          for (int c = 0; c < 8; c++)
            payloads[c] = {32'(base_id + w), 32'(c), 32'(dst_target), 32'hC0DE_0000 + 32'(w * 16 + c)};
          local_write = 1'b1;
          local_row   = 6'(w);
          local_data  = payloads;
          @(negedge clk);
        end
        local_write = 1'b0;

        // Even chips (0,2,4,6) have 1-cycle wire delay; odd chips (1,3,5,7) have 0-cycle wire delay
        link_delay = 8'b0101_0101;
        exp_flight = 16'd8;
        route_mode = 2'b00;
        chip_icu_en = 8'hFF;
        for (int w = 0; w < num_waves; w++) begin
          // Cycle 0: even chips (0,2) READ_WEST; Cycle 1: odd chips (1,3) READ_WEST
          // Wait: also fire chip 2 at cycle 2 and chip 3 at cycle 3 for back-to-back pair collisions!
          // Pair A: chip 0 (T0, dly=1 -> switch T1, rel=T8) vs chip 1 (T1, dly=0 -> switch T1, rel=T9)
          // Pair B: chip 2 (T2, dly=1 -> switch T3, rel=T10) vs chip 3 (T3, dly=0 -> switch T3, rel=T11)
          // All 4 hit dst_target over 4 consecutive cycles with 2 guaranteed switch contentions per wave!
          bundle = '0;
          // t=0: chip 0 READ
          mem_r = '0; mem_r.target_slice = SLICE_MEM_W; mem_r.mem_op = MEM_READ_WEST;
          mem_r.mem_base_addr = 16'(w); mem_r.dst_stream = 5'd0; mem_r.dst_dir_west = 1'b1;
          bundle[0][SLICE_MEM_W] = mem_r;
          @(negedge clk);

          // t=1: chip 1 READ
          bundle = '0;
          bundle[1][SLICE_MEM_W] = mem_r;
          @(negedge clk);

          // t=2: chip 0 NIM_SEND (ts=T0) + chip 2 READ
          bundle = '0;
          nim_s = '0; nim_s.target_slice = SLICE_NIM; nim_s.nim_op = NIM_SEND;
          nim_s.src_stream_a = 5'd16; nim_s.imm16 = {13'd0, dst_target[2:0]};
          bundle[0][SLICE_NIM]   = nim_s;
          bundle[2][SLICE_MEM_W] = mem_r;
          @(negedge clk);

          // t=3: chip 1 NIM_SEND (ts=T1) + chip 3 READ
          bundle = '0;
          bundle[1][SLICE_NIM]   = nim_s;
          bundle[3][SLICE_MEM_W] = mem_r;
          @(negedge clk);

          // t=4: chip 2 NIM_SEND (ts=T2)
          bundle = '0;
          bundle[2][SLICE_NIM] = nim_s;
          @(negedge clk);

          // t=5: chip 3 NIM_SEND (ts=T3)
          bundle = '0;
          bundle[3][SLICE_NIM] = nim_s;
          @(negedge clk);

          bundle = '0;
          repeat (12) @(negedge clk);
        end
        chip_icu_en = 8'h00;
      end
    endtask

    task run_phase(uvm_phase phase);
      int mode;
      logic [7:0][2:0] dsts;
      phase.raise_objection(this);
      if (!$value$plusargs("STRESS_MODE=%d", mode)) mode = 0;

      repeat (5) @(negedge clk);
      rst_n = 1'b1;
      while (link_up !== 8'hFF) @(negedge clk);
      @(negedge clk);

      case (mode)
        0: begin
          // MODE 0: Sustained 4-to-1 hotspot contention across rotating destinations + plesiochronous delay
          link_delay = 8'b1010_0101;
          for (int d = 0; d < 8; d++) begin
            run_hotspot_burst(d, 4, 100 + d * 10);
          end
          if (total_contention_cycles == 0)
            `uvm_fatal("STRESS_NO_CONTEND", "expected elastic contention buffering")
        end
        1: begin
          // MODE 1: All 4 Dragonfly routing modes (Crossbar, Ring E/W, UGAL Adaptive, MoE Butterfly 0..7)
          exp_flight = 16'd6;
          // 1a. Crossbar random permutations
          route_mode = 2'b00;
          for (int w = 0; w < 8; w++) begin
            for (int c = 0; c < 8; c++) dsts[c] = 3'((c + w + 1) % 8);
            send_wave(8'hFF, dsts, 200 + w, 8'h00);
          end
          // 1b. Bidirectional Ring East & West
          route_mode = 2'b01;
          for (int dir = 0; dir < 2; dir++) begin
            ring_west = dir[0];
            for (int w = 0; w < 4; w++) begin
              for (int c = 0; c < 8; c++) dsts[c] = 3'(c);
              send_wave(8'hFF, dsts, 220 + dir * 10 + w, 8'h00);
            end
          end
          // 1c. UGAL Adaptive non-minimal routing (c^4 when congested)
          route_mode = 2'b10;
          cong_mask  = 8'hFF;
          for (int w = 0; w < 4; w++) begin
            for (int c = 0; c < 8; c++) dsts[c] = 3'((c + 1) % 8);
            send_wave(8'hFF, dsts, 250 + w, 8'h00);
          end
          cong_mask = 8'h00;
          // 1d. MoE Butterfly XOR involution for all 8 stages (0..7)
          route_mode = 2'b11;
          for (int st = 0; st < 8; st++) begin
            bstage = st[2:0];
            for (int c = 0; c < 8; c++) dsts[c] = 3'(c);
            send_wave(8'hFF, dsts, 270 + st, 8'h00);
          end
        end
        2: begin
          // MODE 2: Burst CRC-16 corruption + Go-Back-N replay + heterogeneous link delay
          exp_flight = 16'd6;
          route_mode = 2'b00;
          link_delay = 8'b1100_1010;
          for (int w = 0; w < 16; w++) begin
            for (int c = 0; c < 8; c++) dsts[c] = 3'((c + (w % 7) + 1) % 8);
            // Inject CRC-16 corruption on rotating subsets of links!
            send_wave(8'hFF, dsts, 300 + w, (w % 2 == 0) ? 8'hFF : 8'b1010_0101);
          end
          if (total_crc_events < 64)
            `uvm_fatal("STRESS_CRC_CNT", $sformatf("expected >=64 CRC recoveries, got %0d", total_crc_events))
        end
        3: begin
          // MODE 3: Link Retrain Anomaly + RealSync Schedule-Collision Fault Detection & Zero-Leak Recovery
          exp_flight = 16'd6;
          route_mode = 2'b00;
          for (int c = 0; c < 8; c++) dsts[c] = 3'((c + 1) % 8);
          send_wave(8'hFF, dsts, 400, 8'hFF); // pre-retrain with CRC replay
          // Trigger live link retrain across all 8 chips!
          expect_fault_window = 1'b1;
          retrain = 1'b1;
          @(negedge clk);
          retrain = 1'b0;
          // Verify link drops and cleanly retrains back to ACTIVE (8'hFF) within bounded watchdog!
          begin
            int wd = 0;
            while (link_up === 8'hFF && wd < 20) begin @(negedge clk); wd++; end
            if (link_up === 8'hFF) `uvm_fatal("STRESS_RETRAIN", "link never left ACTIVE on retrain_req")
            wd = 0;
            while (link_up !== 8'hFF && wd < 50) begin @(negedge clk); wd++; end
            if (link_up !== 8'hFF) `uvm_fatal("STRESS_DEADLOCK", "link failed to recover after retrain")
          end
          repeat (4) @(negedge clk);

          // Fault Detection Check: intentionally fire 2 same-timestamp packets to chip 0!
          // Must assert cluster_realsync_err_o (deskew_err_o) AND clear colliding slots without leaking!
          fault_events_seen = 0;
          for (int c = 0; c < 8; c++) dsts[c] = 3'd0;
          send_wave(8'b0000_0011, dsts, 410, 8'h00);
          if (fault_events_seen == 0)
            `uvm_fatal("STRESS_NO_FAULT", "same-timestamp RealSync release collision was not flagged by deskew_err_o")

          expect_fault_window = 1'b0;
          // Post-recovery traffic MUST deliver 100% cleanly with zero leaked deskew slots!
          for (int w = 0; w < 8; w++) begin
            for (int c = 0; c < 8; c++) dsts[c] = 3'((c + 3) % 8);
            send_wave(8'hFF, dsts, 420 + w, (w == 2) ? 8'hFF : 8'h00);
          end
        end
        default: `uvm_fatal("STRESS_CFG", "unknown STRESS_MODE")
      endcase

      // Final drain & strict zero-leak verification
      repeat (20) @(negedge clk);
      for (int c = 0; c < 8; c++) begin
        if (expected_q[c].size() != 0)
          `uvm_fatal("STRESS_LEAK", $sformatf("chip=%0d leaked %0d unretired txns", c, expected_q[c].size()))
      end
      if (total_sent == 0 || total_retired != total_sent)
        `uvm_fatal("STRESS_MISMATCH", $sformatf("sent=%0d retired=%0d", total_sent, total_retired))

      `uvm_info("NEW_UVM_PASS", $sformatf(
        "mode=%0d sent=%0d retired=%0d crc_recovered=%0d contention_cycles=%0d cycles=%0d",
        mode, total_sent, total_retired, total_crc_events, total_contention_cycles, cyc), UVM_NONE)
      phase.drop_objection(this);
    endtask
  endclass

  initial run_test();
endmodule
