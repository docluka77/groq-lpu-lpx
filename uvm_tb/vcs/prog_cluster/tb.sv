`timescale 1ns/1ps
`include "uvm_macros.svh"

module prog_cluster_top;
  import uvm_pkg::*;
  import groq_pkg::*;

  bit clk = 0;
  bit rst_n = 0;
  always #5 clk = ~clk;

  bit run_en = 0;
  logic [7:0] chip_mask = 8'hFF;
  wire all_halted;
  wire [7:0] pcs_link_up;
  wire [15:0] exec_cycles;

  bit imem_wr_en = 0;
  logic [2:0] imem_wr_chip = 0;
  bit imem_wr_bcast = 0;
  logic [2:0] imem_wr_slice = 0;
  logic [9:0] imem_wr_addr = 0;
  logic [VLIW_INSTR_BITS-1:0] imem_wr_data = '0;

  logic [2:0] dma_target_chip = 0;
  bit dma_bcast = 0;
  bit dma_desc_valid = 0;
  logic [127:0] dma_desc_data = '0;
  wire dma_desc_ready;
  bit dma_payload_valid = 0;
  logic [127:0] dma_payload_data = '0;
  logic [15:0] dma_payload_parity = '0;
  wire dma_payload_ready;
  wire dma_busy, dma_done_irq;

  bit [7:0] link_delay = '0;
  logic [15:0] exp_flight = 16'd4;
  bit [7:0] crc_inj = '0;
  logic [15:0] crc_mask = 16'h0001;

  wire [7:0][7:0][15:0] chip_pc;
  wire [7:0][7:0] chip_halted;
  wire [7:0] c2c_tx_valid, deskew_release, sink_valid, readback_valid;
  wire [7:0][2:0] routed_dst;
  wire [7:0][127:0] readback_data;
  wire [7:0] crc16_err, realsync_err, ecc_double_err;
  wire imem_oob_fault, fault_sticky;

  groq_programmable_cluster #(
    .P_NUM_CHIPS  (8),
    .P_IMEM_DEPTH (1024),
    .P_SNAPSHOT   (1),
`ifdef GROQ_TEST_INT8_PRODUCT_REG
    .P_MXM_INT8_ONLY (1),
`endif
    .P_LOCAL_FILL (0)
  ) dut (
    .clk                      (clk),
    .rst_n                    (rst_n),
    .run_enable_i             (run_en),
    .chip_mask_i              (chip_mask),
    .all_halted_o             (all_halted),
    .pcs_link_up_o            (pcs_link_up),
    .exec_cycles_o            (exec_cycles),
    .imem_wr_en_i             (imem_wr_en),
    .imem_wr_chip_i           (imem_wr_chip),
    .imem_wr_bcast_i          (imem_wr_bcast),
    .imem_wr_slice_i          (imem_wr_slice),
    .imem_wr_addr_i           (imem_wr_addr),
    .imem_wr_data_i           (imem_wr_data),
    .dma_target_chip_i        (dma_target_chip),
    .dma_bcast_all_chips_i    (dma_bcast),
    .dma_desc_push_valid_i    (dma_desc_valid),
    .dma_desc_push_data_i     (dma_desc_data),
    .dma_desc_push_ready_o    (dma_desc_ready),
    .dma_payload_valid_i      (dma_payload_valid),
    .dma_payload_data_i       (dma_payload_data),
    .dma_payload_parity_i     (dma_payload_parity),
    .dma_payload_ready_o      (dma_payload_ready),
    .dma_busy_o               (dma_busy),
    .dma_done_irq_o           (dma_done_irq),
    .local_write_i            (1'b0),
    .local_ready_o            (),
    .local_row_i              (6'd0),
    .local_data_i             ('0),
    .cluster_route_mode_i     (2'b00),
    .ring_dir_west_i          (1'b0),
    .congestion_mask_i        (8'h00),
    .butterfly_stage_i        (3'd0),
    .link_delay_en_i          (link_delay),
    .expected_flight_cycles_i (exp_flight),
    .pcs_err_inject_en_i      (crc_inj),
    .pcs_err_inject_mask_i    (crc_mask),
    .chip_pc_slice_o          (chip_pc),
    .chip_slice_halted_o      (chip_halted),
    .c2c_tx_valid_o           (c2c_tx_valid),
    .deskew_release_o         (deskew_release),
    .routed_dst_o             (routed_dst),
    .sink_valid_o             (sink_valid),
    .readback_valid_o         (readback_valid),
    .readback_data_o          (readback_data),
    .crc16_err_o              (crc16_err),
    .realsync_err_o           (realsync_err),
    .ecc_double_err_o         (ecc_double_err),
    .imem_oob_fault_o         (imem_oob_fault),
    .fault_sticky_o           (fault_sticky)
  );

  function automatic logic [15:0] calc_parity16(input logic [127:0] d);
    logic [15:0] p;
    begin
      for (int b = 0; b < 16; b++) p[b] = ^d[b*8 +: 8];
      calc_parity16 = p;
    end
  endfunction

  // Expected readback oracle keyed by (cycle * 8 + dst_chip)
  logic [127:0] exp_map[int];
  int exp_total = 0;
  int obs_total = 0;
  int crc_injected_cnt = 0;
  bit inject_crc_mode = 0;
  int crc_seen_cnt = 0;

  always @(posedge clk) begin
    if (rst_n && run_en && (&pcs_link_up)) begin
      if (fault_sticky || imem_oob_fault || |ecc_double_err || |realsync_err) begin
        `uvm_fatal("PROG_FAULT", $sformatf("cyc=%0d sticky=%b oob=%b ecc=%b rs=%b",
                   exec_cycles, fault_sticky, imem_oob_fault, ecc_double_err, realsync_err))
      end
      for (int c = 0; c < 8; c++) begin
        int key;
        if (crc16_err[c]) crc_seen_cnt++;
        if (readback_valid[c]) begin
          key = int'(exec_cycles) * 8 + c;
          if (!exp_map.exists(key)) begin
            `uvm_fatal("PROG_UNEXPECTED", $sformatf("unexpected readback cyc=%0d chip=%0d data=%032h",
                       exec_cycles, c, readback_data[c]))
          end
          if (readback_data[c] !== exp_map[key]) begin
            `uvm_fatal("PROG_DATA", $sformatf("mismatch cyc=%0d chip=%0d got=%032h want=%032h",
                       exec_cycles, c, readback_data[c], exp_map[key]))
          end
          $display("READBACK cyc=%0d chip=%0d data=%032h", exec_cycles, c, readback_data[c]);
          exp_map.delete(key);
          obs_total++;
        end
      end
    end
  end

  class prog_test extends uvm_test;
    `uvm_component_utils(prog_test)
    function new(string name, uvm_component parent);
      super.new(name, parent);
    endfunction

    task dma_write_word(input int chip, input int is_east, input int bank, input int row, input logic [127:0] data);
      logic [127:0] desc;
      begin
        // Exact descriptor layout from rtl/groq_pcie_c2c_dma.sv:
        // [1:0]=target (01=SRAM_W, 10=SRAM_E), [4:2]=bank, [23:8]=base_addr,
        // [31:24]=stride, [39:32]=burst_len, [55:40]=sched_start_cycle
        desc = '0;
        desc[1:0]   = is_east ? 2'b10 : 2'b01;
        desc[4:2]   = {1'b0, bank[1:0]};
        desc[23:8]  = row[15:0];
        desc[31:24] = 8'd1;
        desc[39:32] = 8'd1;
        desc[55:40] = 16'd0;
        dma_target_chip = chip[2:0];
        dma_bcast       = 1'b0;
        // Wait for desc ready
        while (!dma_desc_ready) @(negedge clk);
        dma_desc_valid = 1'b1;
        dma_desc_data  = desc;
        @(negedge clk);
        dma_desc_valid = 1'b0;
        // Wait for payload ready
        while (!dma_payload_ready) @(negedge clk);
        dma_payload_valid  = 1'b1;
        dma_payload_data   = data;
        dma_payload_parity = calc_parity16(data);
        @(negedge clk);
        dma_payload_valid  = 1'b0;
        while (dma_busy) @(negedge clk);
      end
    endtask

    task run_phase(uvm_phase phase);
      string workdir;
      int fd, chip, sl, addr, is_east, bank, row, cyc;
      logic [VLIW_INSTR_BITS-1:0] ins;
      logic [127:0] word;
      int imem_cnt = 0;
      int sram_cnt = 0;
      int guard = 0;
      phase.raise_objection(this);

      if (!$value$plusargs("MODE_DIR=%s", workdir))
        `uvm_fatal("PROG_CFG", "missing +MODE_DIR=")
      inject_crc_mode = $test$plusargs("INJECT_CRC");

      repeat (5) @(negedge clk);
      rst_n = 1'b1;
      repeat (2) @(negedge clk);

      // 1. Load compressed 144-bit IMEM instructions across all 8 chips x 8 slices
      fd = $fopen({workdir, "/imem_load.txt"}, "r");
      if (fd == 0) `uvm_fatal("PROG_IO", "cannot open imem_load.txt")
      while ($fscanf(fd, "%d %d %d %h", chip, sl, addr, ins) == 4) begin
        imem_wr_en    = 1'b1;
        imem_wr_chip  = chip[2:0];
        imem_wr_bcast = 1'b0;
        imem_wr_slice = sl[2:0];
        imem_wr_addr  = addr[9:0];
        imem_wr_data  = ins;
        @(negedge clk);
        imem_cnt++;
      end
      imem_wr_en = 1'b0;
      $fclose(fd);

      // 2. Load West & East SRAM weights and activations via real cluster DMA engine
      fd = $fopen({workdir, "/sram_init.txt"}, "r");
      if (fd == 0) `uvm_fatal("PROG_IO", "cannot open sram_init.txt")
      while ($fscanf(fd, "%d %d %d %d %h", chip, is_east, bank, row, word) == 5) begin
        dma_write_word(chip, is_east, bank, row, word);
        sram_cnt++;
      end
      $fclose(fd);

      // 3. Load golden cycle-exact readback expectations
      fd = $fopen({workdir, "/expected_readback.txt"}, "r");
      if (fd == 0) `uvm_fatal("PROG_IO", "cannot open expected_readback.txt")
      while ($fscanf(fd, "%d %d %h", cyc, chip, word) == 3) begin
        exp_map[cyc * 8 + chip] = word;
        exp_total++;
      end
      $fclose(fd);

      // Wait until all 8 PCS links finish training
      while (pcs_link_up !== 8'hFF) @(negedge clk);
      @(negedge clk);

      // 4. Launch autonomous IMEM execution across all 8 chips!
      run_en = 1'b1;
      while (!all_halted && guard < 40000) begin
        @(negedge clk);
        // Optional CRC-16 injection on live C2C traffic (valid in II=2 replay-safe mode)
        if (inject_crc_mode && (c2c_tx_valid == 8'hFF) && ((exec_cycles % 12) == 0)) begin
          crc_inj = 8'hFF;
          crc_injected_cnt += 8;
        end else begin
          crc_inj = 8'h00;
        end
        guard++;
      end
      crc_inj = 8'h00;
      repeat (10) @(negedge clk);

      if (!all_halted) `uvm_fatal("PROG_TIMEOUT", $sformatf("did not halt within %0d cycles", guard))
      if (exp_map.num() != 0 || obs_total != exp_total)
        `uvm_fatal("PROG_COUNT", $sformatf("observed=%0d expected=%0d remaining=%0d", obs_total, exp_total, exp_map.num()))
      if (inject_crc_mode && crc_seen_cnt == 0)
        `uvm_fatal("PROG_CRC", "expected CRC-16 recovery events but observed 0")

      `uvm_info("NEW_UVM_PASS", $sformatf("imem=%0d sram=%0d cycles=%0d readbacks=%0d crc_recovered=%0d",
                imem_cnt, sram_cnt, exec_cycles, obs_total, crc_seen_cnt), UVM_NONE)
      phase.drop_objection(this);
    endtask
  endclass

  initial run_test();
endmodule
