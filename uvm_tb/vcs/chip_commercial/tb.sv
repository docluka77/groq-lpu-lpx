`timescale 1ns/1ps
`include "uvm_macros.svh"
import uvm_pkg::*;
import groq_pkg::*;

interface chip_comm_if (input logic clk);
  logic        rst_n;
  logic        scan_mode;

  // APB3 CSR
  logic        psel, penable, pwrite;
  logic [11:0] paddr;
  logic [31:0] pwdata, prdata;
  logic        pready, pslverr, irq;

  // DMA
  logic        dma_desc_valid, dma_desc_ready;
  logic [127:0] dma_desc_data;
  logic        dma_pay_valid, dma_pay_ready;
  logic [127:0] dma_pay_data;
  logic [15:0] dma_pay_parity;
  logic [7:0]  dma_sl_mask;

  // C2C PCS
  logic        rx_ts1, rx_ts2, deskew_done, retrain_req, nack_req_in;
  logic [1:0]  nack_seq_in;
  logic [15:0] rx_ts;
  logic [7:0]  rx_crc8;
  logic        phy_rx_valid;
  logic [161:0] phy_rx_frame;
  logic        phy_tx_valid, link_up, replay_active, nack_req_out;
  logic [161:0] phy_tx_frame;
  logic [1:0]  nack_seq_out;

  // Telemetry
  logic        obs_east_v, obs_west_v;
  logic [127:0] obs_east_d, obs_west_d;
  logic [7:0]  slice_halted, droop_bleed;
  logic [11:0] fault_flags;
  logic        emerg_throttle;
endinterface

// Lockstep verification harness for 1-stage vs 2-stage VXM & HeadReduce
interface pipe_lockstep_if (input logic clk);
  logic         rst_n;
  // VXM lockstep
  logic         vxm_valid;
  logic [3:0]   vxm_op, vxm_prec;
  logic [2:0]   vxm_shift;
  logic         vxm_use_acc;
  logic [127:0] vxm_a, vxm_b, vxm_c;
  logic [511:0] vxm_acc_in;
  logic         vxm0_v, vxm1_v;
  logic [127:0] vxm0_d, vxm1_d;
  logic [511:0] vxm0_acc, vxm1_acc;
  // HeadReduce lockstep
  logic [7:0]   hr_valid_i;
  logic [7:0]   hr0_ready_o, hr1_ready_o;
  logic [7:0][2:0]   hr_src_i;
  logic [7:0][31:0]  hr_tag_i;
  logic [7:0][127:0] hr_data_i;
  logic         hr0_valid_o, hr1_valid_o;
  logic         hr_ready_i;
  logic [3:0]   hr0_tile_o, hr1_tile_o;
  logic [6:0]   hr0_row_o, hr1_row_o;
  logic [31:0][31:0] hr0_logits_o, hr1_logits_o;
  logic [8:0]   hr0_top1_o, hr1_top1_o;
  logic         hr0_fault_o, hr1_fault_o;
endinterface

class chip_commercial_test extends uvm_test;
  `uvm_component_utils(chip_commercial_test)
  virtual chip_comm_if     vif1;
  virtual chip_comm_if     vif2;
  virtual pipe_lockstep_if pif;
  string mode = "full";

  localparam logic [11:0] REG_CHIP_ID        = 12'h000;
  localparam logic [11:0] REG_VERSION        = 12'h004;
  localparam logic [11:0] REG_CTRL           = 12'h008;
  localparam logic [11:0] REG_STATUS         = 12'h00C;
  localparam logic [11:0] REG_FAULT_STATUS   = 12'h010;
  localparam logic [11:0] REG_IRQ_ENABLE     = 12'h014;
  localparam logic [11:0] REG_IRQ_STATUS     = 12'h018;
  localparam logic [11:0] REG_DROOP_CFG      = 12'h028;
  localparam logic [11:0] REG_DROOP_THRESH   = 12'h02C;
  localparam logic [11:0] REG_DROOP_TELEM    = 12'h030;
  localparam logic [11:0] REG_EFUSE_REPAIR_W = 12'h034;
  localparam logic [11:0] REG_ERR_INJ_MASK_0 = 12'h03C;
  localparam logic [11:0] REG_PERF_ACTIVE    = 12'h04C;
  localparam logic [11:0] REG_ECC_SEC_CNT    = 12'h050;
  localparam logic [11:0] REG_ECC_DED_CNT    = 12'h054;
  localparam logic [11:0] REG_DROOP_DMA_CNT  = 12'h058;
  localparam logic [11:0] REG_OBS_CTRL       = 12'h05C;

  function new(string name = "chip_commercial_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual chip_comm_if)::get(this, "", "vif1", vif1))
      `uvm_fatal("NO_VIF1", "Missing vif1")
    if (!uvm_config_db#(virtual chip_comm_if)::get(this, "", "vif2", vif2))
      `uvm_fatal("NO_VIF2", "Missing vif2")
    if (!uvm_config_db#(virtual pipe_lockstep_if)::get(this, "", "pif", pif))
      `uvm_fatal("NO_PIF", "Missing pif")
    void'($value$plusargs("MODE=%s", mode));
  endfunction

  function automatic logic [15:0] calc_parity(input logic [127:0] d);
    logic [15:0] p;
    for (int i = 0; i < 16; i++) p[i] = ^d[i*8 +: 8];
    return p;
  endfunction

  function automatic logic [143:0] mk_vliw(
    input logic [3:0]  target_slice,
    input icu_op_e     icu_op,
    input mem_op_e     mem_op,
    input logic [4:0]  dst_stream,
    input logic        dst_west,
    input logic [15:0] mem_base_addr,
    input logic [15:0] nop_cnt = 16'd0
  );
    groq_vliw_instr_t ins;
    ins               = '0;
    ins.target_slice  = target_slice;
    ins.icu_op        = icu_op;
    ins.mem_op        = mem_op;
    ins.dst_stream    = dst_stream;
    ins.dst_dir_west  = dst_west;
    ins.mem_base_addr = mem_base_addr;
    ins.nop_delay_cnt = nop_cnt;
    return ins;
  endfunction

  task automatic apb_write(virtual chip_comm_if v, input logic [11:0] addr, input logic [31:0] data, output logic slverr);
    @(negedge v.clk);
    v.psel    = 1'b1;
    v.penable = 1'b0;
    v.pwrite  = 1'b1;
    v.paddr   = addr;
    v.pwdata  = data;
    @(negedge v.clk);
    v.penable = 1'b1;
    @(posedge v.clk);
    #1;
    slverr = v.pslverr;
    @(negedge v.clk);
    v.psel    = 1'b0;
    v.penable = 1'b0;
    v.pwrite  = 1'b0;
  endtask

  task automatic apb_read(virtual chip_comm_if v, input logic [11:0] addr, output logic [31:0] data, output logic slverr);
    @(negedge v.clk);
    v.psel    = 1'b1;
    v.penable = 1'b0;
    v.pwrite  = 1'b0;
    v.paddr   = addr;
    @(negedge v.clk);
    v.penable = 1'b1;
    @(posedge v.clk);
    #1;
    data   = v.prdata;
    slverr = v.pslverr;
    @(negedge v.clk);
    v.psel    = 1'b0;
    v.penable = 1'b0;
  endtask

  task automatic dma_send_single(
    virtual chip_comm_if v,
    input logic [1:0]   target,
    input logic [2:0]   sel,
    input logic [15:0]  base_addr,
    input logic [143:0] full_word,
    input bit           corrupt_parity = 1'b0
  );
    logic [127:0] desc;
    logic [15:0]  par;
    desc        = '0;
    desc[1:0]   = target;
    desc[4:2]   = sel;
    desc[23:8]  = base_addr;
    desc[31:24] = 8'd1;
    desc[39:32] = 8'd1;
    desc[55:40] = 16'd0;
    desc[71:56] = full_word[143:128];
    par = calc_parity(full_word[127:0]) ^ (corrupt_parity ? 16'h0001 : 16'h0000);

    @(negedge v.clk);
    v.dma_desc_valid = 1'b1;
    v.dma_desc_data  = desc;
    @(posedge v.clk);
    @(negedge v.clk);
    v.dma_desc_valid = 1'b0;

    // Wait until dma_pay_ready
    repeat (6) begin
      @(negedge v.clk);
      if (v.dma_pay_ready) break;
    end
    v.dma_pay_valid  = 1'b1;
    v.dma_pay_data   = full_word[127:0];
    v.dma_pay_parity = par;
    @(posedge v.clk);
    @(negedge v.clk);
    v.dma_pay_valid  = 1'b0;
    repeat (2) @(posedge v.clk);
  endtask

  task automatic init_chip_vif(virtual chip_comm_if v);
    v.rst_n          = 1'b0;
    v.scan_mode      = 1'b0;
    v.psel           = 1'b0;
    v.penable        = 1'b0;
    v.pwrite         = 1'b0;
    v.paddr          = '0;
    v.pwdata         = '0;
    v.dma_desc_valid = 1'b0;
    v.dma_desc_data  = '0;
    v.dma_pay_valid  = 1'b0;
    v.dma_pay_data   = '0;
    v.dma_pay_parity = '0;
    v.dma_sl_mask    = 8'hFF;
    v.rx_ts1         = 1'b1;
    v.rx_ts2         = 1'b1;
    v.deskew_done    = 1'b1;
    v.retrain_req    = 1'b0;
    v.nack_req_in    = 1'b0;
    v.nack_seq_in    = 2'd0;
    v.rx_ts          = 16'd0;
    v.rx_crc8        = 8'd0;
    v.phy_rx_valid   = 1'b0;
    v.phy_rx_frame   = '0;
    repeat (4) @(posedge v.clk);
    v.rst_n = 1'b1;
    repeat (4) @(posedge v.clk);
  endtask

  task automatic run_chip_commercial_flow(virtual chip_comm_if v, int expected_superlanes);
    logic [31:0] rdat;
    logic        serr;
    logic [127:0] test_vec, obs_cap;
    int          waited;
    bit          saw_obs;

    init_chip_vif(v);

    // 1. Silicon ID, Version & Illegal Address Error Check
    apb_read(v, REG_CHIP_ID, rdat, serr);
    if (serr || rdat !== 32'h4752_5133)
      `uvm_fatal("CSR_ID", $sformatf("Expected CHIP_ID=0x47525133, got 0x%08x serr=%0b", rdat, serr))
    apb_read(v, REG_VERSION, rdat, serr);
    if (serr || rdat[15:8] !== expected_superlanes[7:0] || rdat[7:0] !== 8'd8)
      `uvm_fatal("CSR_VER", $sformatf("Unexpected VERSION=0x%08x", rdat))
    apb_read(v, 12'hFFC, rdat, serr);
    if (!serr || rdat !== 32'hDEAD_BEEF)
      `uvm_fatal("CSR_ERR", $sformatf("Invalid addr did not trigger pslverr: rdat=0x%08x serr=%0b", rdat, serr))

    // 2. Enable IRQs + Power-On Self-Test (March C- MBIST across all SRAM banks)
    apb_write(v, REG_IRQ_ENABLE, 32'h0000_7FFF, serr);
    apb_write(v, REG_CTRL, 32'h0000_003C, serr); // mbist_en=1, droop_en=1, c2c_en=1
    waited = 0;
    forever begin
      apb_read(v, REG_STATUS, rdat, serr);
      if (rdat[12]) break; // mbist_done
      waited++;
      if (waited > 600) `uvm_fatal("MBIST_TO", "MBIST timed out")
    end
    if (rdat[13]) `uvm_fatal("MBIST_FAIL", "MBIST reported failure on healthy SRAM")
    if (!v.irq)   `uvm_fatal("IRQ_MBIST", "Expected IRQ asserted on MBIST completion")
    // Disable MBIST & clear IRQ status (RW1C)
    apb_write(v, REG_CTRL, 32'h0000_001C, serr);
    apb_write(v, REG_IRQ_STATUS, 32'h0000_FFFF, serr);

    // 3. Configure eFuse Row-Repair on West Bank 0 Addr 2 & DMA-load SRAM + IMEM
    apb_write(v, REG_EFUSE_REPAIR_W, 32'h0000_0021, serr); // bank_en=0001, addr=2
    test_vec = 128'h1122_3344_5566_7788_99AA_BBCC_DDEE_FF01;
    // Negative check: corrupt parity must NOT write and MUST set dma_parity_err
    dma_send_single(v, 2'b01, 3'd0, 16'd2, {16'd0, test_vec}, 1'b1);
    apb_read(v, REG_FAULT_STATUS, rdat, serr);
    if (!rdat[8]) `uvm_fatal("DMA_PAR", $sformatf("Expected dma_parity_err bit[8], got 0x%08x", rdat))
    // Soft-reset core to flush aborted DMA descriptor, verify FAULT_STATUS survives soft-reset!
    apb_write(v, REG_CTRL, 32'h0000_001E, serr); // soft_rst=1
    repeat (3) @(posedge v.clk);
    apb_read(v, REG_FAULT_STATUS, rdat, serr);
    if (!rdat[8]) `uvm_fatal("SOFT_RST_LOG", "FAULT_STATUS lost across core soft-reset!")
    apb_write(v, REG_FAULT_STATUS, 32'h0000_0FFF, serr); // W1C clear
    apb_write(v, REG_IRQ_STATUS, 32'h0000_FFFF, serr);
    apb_write(v, REG_CTRL, 32'h0000_001C, serr); // release soft_rst
    repeat (3) @(posedge v.clk);

    // Clean DMA write to repaired row (West Bank 0 Addr 2)
    dma_send_single(v, 2'b01, 3'd0, 16'd2, {16'd0, test_vec}, 1'b0);

    // DMA-load VLIW program: Slice 1 (MEM_W) reads Bank 0 Addr 2 -> East Stream 0, then all slices HALT
    for (int s = 0; s < 8; s++) begin
      logic [143:0] b0, b1;
      if (s == SLICE_MEM_W) begin
        b0 = mk_vliw(4'(s), ICU_NOP, MEM_READ_EAST, 5'd0, 1'b0, 16'd2);
        b1 = mk_vliw(4'(s), ICU_HALT, MEM_NOP, 5'd0, 1'b0, 16'd0);
      end else begin
        b0 = mk_vliw(4'(s), ICU_NOP_DELAY, MEM_NOP, 5'd0, 1'b0, 16'd0, 16'd2);
        b1 = mk_vliw(4'(s), ICU_HALT, MEM_NOP, 5'd0, 1'b0, 16'd0);
      end
      dma_send_single(v, 2'b00, s[2:0], 16'd0, b0, 1'b0);
      dma_send_single(v, 2'b00, s[2:0], 16'd1, b1, 1'b0);
    end

    // Observe Slice 2 (SXM, 1 hop east of MEM_W) East Stream 0
    apb_write(v, REG_OBS_CTRL, {25'd0, 4'd0, 3'd2}, serr);
    // Inject single-bit SRAM ECC error (bit 5) to verify transparent SECDED healing!
    apb_write(v, REG_ERR_INJ_MASK_0, 32'h0000_0020, serr);
    apb_write(v, REG_CTRL, 32'h0000_005D, serr); // icu_en=1, err_inj=1, droop=1, c2c=1

    saw_obs = 1'b0;
    obs_cap = '0;
    repeat (20) begin
      @(posedge v.clk);
      #1;
      if (v.obs_east_v && !saw_obs) begin
        saw_obs = 1'b1;
        obs_cap = v.obs_east_d;
      end
    end
    if (!saw_obs || obs_cap !== test_vec)
      `uvm_fatal("ECC_HEAL", $sformatf("SECDED failed to heal 1-bit flip! saw=%0b got=%032x exp=%032x", saw_obs, obs_cap, test_vec))

    apb_read(v, REG_ECC_SEC_CNT, rdat, serr);
    if (rdat < 1) `uvm_fatal("ECC_SEC_CNT", $sformatf("Expected ECC_SEC_CNT>=1, got %0d", rdat))
    apb_read(v, REG_PERF_ACTIVE, rdat, serr);
    if (rdat < 1) `uvm_fatal("PERF_ACT", "Expected PERF_ACTIVE_CYC >= 1")
    apb_read(v, REG_DROOP_DMA_CNT, rdat, serr);
    if (rdat[31:16] < 17) `uvm_fatal("DMA_BEATS", $sformatf("Expected >=17 DMA beats, got %0d", rdat[31:16]))

    // 4. Inject Double-Bit ECC Error (DED) + Thermal/Droop Emergency Threshold Check
    apb_write(v, REG_CTRL, 32'h0000_001E, serr); // soft_rst core
    repeat (2) @(posedge v.clk);
    apb_write(v, REG_FAULT_STATUS, 32'h0000_0FFF, serr);
    apb_write(v, REG_ERR_INJ_MASK_0, 32'h0000_0003, serr); // 2-bit flip
    apb_write(v, REG_DROOP_THRESH, 32'd900, serr);         // > Vdd nominal (850mV) -> emerg_throttle
    apb_write(v, REG_CTRL, 32'h0000_001C, serr);           // release soft_rst
    repeat (2) @(posedge v.clk);
    dma_send_single(v, 2'b01, 3'd0, 16'd2, {16'd0, test_vec}, 1'b0);
    for (int s = 0; s < 8; s++) begin
      logic [143:0] b0, b1;
      b0 = (s == SLICE_MEM_W) ? mk_vliw(4'(s), ICU_NOP, MEM_READ_EAST, 5'd0, 1'b0, 16'd2)
                              : mk_vliw(4'(s), ICU_NOP, MEM_NOP, 5'd0, 1'b0, 16'd0);
      b1 = mk_vliw(4'(s), ICU_HALT, MEM_NOP, 5'd0, 1'b0, 16'd0);
      dma_send_single(v, 2'b00, s[2:0], 16'd0, b0, 1'b0);
      dma_send_single(v, 2'b00, s[2:0], 16'd1, b1, 1'b0);
    end
    apb_write(v, REG_CTRL, 32'h0000_005D, serr);
    repeat (12) @(posedge v.clk);

    apb_read(v, REG_FAULT_STATUS, rdat, serr);
    if (!rdat[1]) `uvm_fatal("ECC_DED", $sformatf("Expected DED fault bit[1], got 0x%08x", rdat))
    if (!rdat[9]) `uvm_fatal("DROOP_EMERG", $sformatf("Expected droop_emerg fault bit[9], got 0x%08x", rdat))
    apb_read(v, REG_ECC_DED_CNT, rdat, serr);
    if (rdat < 1) `uvm_fatal("ECC_DED_CNT", "Expected ECC_DED_CNT >= 1")
    apb_read(v, REG_DROOP_TELEM, rdat, serr);
    `uvm_info("CHIP_COMMERCIAL", $sformatf(
      "SL=%0d PASS: ID=GRQ3 MBIST=PASS eFuse=PASS DMA_PAR=PASS SECDED_HEAL=PASS DED=PASS DROOP_VDD=%0dmV TEMP=%0dC SOFT_RST=PASS",
      expected_superlanes, rdat[11:0], rdat[27:20]), UVM_LOW)
  endtask

  task automatic run_pipe_lockstep_flow();
    logic         exp_v_q;
    logic [127:0] exp_d_q;
    logic [511:0] exp_acc_q;
    int           vxm_checks = 0;

    // HeadReduce queues for lockstep comparison under random backpressure
    typedef struct {
      logic [3:0]        tile;
      logic [6:0]        row;
      logic [8:0]        top1;
      logic [31:0][31:0] logits;
    } hr_rec_t;
    hr_rec_t q0[$], q1[$];
    int      hr_checks = 0;

    pif.rst_n       = 1'b0;
    pif.vxm_valid   = 1'b0;
    pif.vxm_op      = 4'd0;
    pif.vxm_prec    = 4'd0;
    pif.vxm_shift   = 3'd0;
    pif.vxm_use_acc = 1'b0;
    pif.vxm_a       = '0;
    pif.vxm_b       = '0;
    pif.vxm_c       = '0;
    pif.vxm_acc_in  = '0;
    pif.hr_valid_i  = '0;
    pif.hr_src_i    = '0;
    pif.hr_tag_i    = '0;
    pif.hr_data_i   = '0;
    pif.hr_ready_i  = 1'b1;
    exp_v_q         = 1'b0;
    exp_d_q         = '0;
    exp_acc_q       = '0;

    repeat (4) @(posedge pif.clk);
    pif.rst_n = 1'b1;
    @(posedge pif.clk);

    // 1. Exhaustive 1-Stage vs 2-Stage VXM Lockstep Check (2,000 random cycles across all 16 opcodes)
    for (int cyc = 0; cyc < 2000; cyc++) begin
      @(negedge pif.clk);
      pif.vxm_valid   = (cyc < 1990) ? ($urandom_range(0, 9) != 0) : 1'b0;
      pif.vxm_op      = (cyc < 512) ? cyc[3:0] : $urandom_range(0, 15);
      pif.vxm_prec    = $urandom_range(0, 7);
      pif.vxm_shift   = $urandom_range(0, 7);
      pif.vxm_use_acc = $urandom_range(0, 1);
      for (int w = 0; w < 4; w++) begin
        pif.vxm_a[w*32 +: 32] = $urandom();
        pif.vxm_b[w*32 +: 32] = $urandom();
        pif.vxm_c[w*32 +: 32] = $urandom();
      end
      for (int w = 0; w < 16; w++) pif.vxm_acc_in[w*32 +: 32] = $urandom();

      @(posedge pif.clk);
      #1;
      if (cyc >= 2) begin
        if (pif.vxm1_v !== exp_v_q)
          `uvm_fatal("VXM_PIPE_V", $sformatf("cyc=%0d vxm1_v=%0b exp=%0b", cyc, pif.vxm1_v, exp_v_q))
        if (exp_v_q) begin
          if (pif.vxm1_d !== exp_d_q || pif.vxm1_acc !== exp_acc_q)
            `uvm_fatal("VXM_PIPE_DATA", $sformatf("cyc=%0d MISMATCH d1=%032x exp=%032x", cyc, pif.vxm1_d, exp_d_q))
          vxm_checks++;
        end
      end
      exp_v_q   = pif.vxm0_v;
      exp_d_q   = pif.vxm0_d;
      exp_acc_q = pif.vxm0_acc;
    end

    // 2. HeadReduce Comb vs Pipelined ArgMax Lockstep Check (4 tiles x 4 rows x 3 planes with backpressure)
    for (int tile = 0; tile < 4; tile++) begin
      for (int row = 0; row < 4; row++) begin
        for (int pl = 0; pl < 3; pl++) begin
          logic [7:0][127:0] beat_data;
          for (int s = 0; s < 8; s++) begin
            for (int w = 0; w < 4; w++) beat_data[s][w*32 +: 32] = $urandom();
          end
          // Drive until both accept (drive separately or keep ready=1 for lockstep, then backpressure test)
          @(negedge pif.clk);
          pif.hr_valid_i = 8'hFF;
          for (int s = 0; s < 8; s++) begin
            pif.hr_src_i[(s+1)%8]  = s[2:0];
            pif.hr_tag_i[(s+1)%8]  = {19'd0, tile[3:0], row[6:0], pl[1:0]};
            pif.hr_data_i[(s+1)%8] = beat_data[s];
          end
          pif.hr_ready_i = 1'b1;
          #1;
          // Sample comb HeadReduce (hr0) BEFORE posedge (combinational handshake),
          // and registered Pipelined HeadReduce (hr1) AFTER posedge!
          if (pif.hr0_valid_o && pif.hr_ready_i)
            q0.push_back('{pif.hr0_tile_o, pif.hr0_row_o, pif.hr0_top1_o, pif.hr0_logits_o});
          @(posedge pif.clk);
          #1;
          if (pif.hr1_valid_o && pif.hr_ready_i)
            q1.push_back('{pif.hr1_tile_o, pif.hr1_row_o, pif.hr1_top1_o, pif.hr1_logits_o});
          // Exercise random stall cycles between beats to test Stage 2 skid backpressure
          @(negedge pif.clk);
          pif.hr_valid_i = 8'h00;
          pif.hr_ready_i = 1'b0;
          @(posedge pif.clk);
          @(negedge pif.clk);
          pif.hr_ready_i = 1'b1;
          @(posedge pif.clk);
          #1;
          if (pif.hr1_valid_o && pif.hr_ready_i)
            q1.push_back('{pif.hr1_tile_o, pif.hr1_row_o, pif.hr1_top1_o, pif.hr1_logits_o});
        end
      end
    end
    // Drain final pipelined output
    repeat (4) begin
      @(negedge pif.clk);
      pif.hr_valid_i = 8'h00;
      pif.hr_ready_i = 1'b1;
      @(posedge pif.clk);
      #1;
      if (pif.hr1_valid_o && pif.hr_ready_i)
        q1.push_back('{pif.hr1_tile_o, pif.hr1_row_o, pif.hr1_top1_o, pif.hr1_logits_o});
    end

    if (q0.size() != 16 || q1.size() != 16)
      `uvm_fatal("HR_PIPE_CNT", $sformatf("Expected 16 HeadReduce outputs each, got q0=%0d q1=%0d", q0.size(), q1.size()))
    for (int i = 0; i < 16; i++) begin
      if (q0[i].tile !== q1[i].tile || q0[i].row !== q1[i].row ||
          q0[i].top1 !== q1[i].top1 || q0[i].logits !== q1[i].logits)
        `uvm_fatal("HR_PIPE_MIS", $sformatf("HeadReduce mismatch idx=%0d top1=%0d vs %0d", i, q0[i].top1, q1[i].top1))
      hr_checks++;
    end
    `uvm_info("PIPE_LOCKSTEP", $sformatf("BIT-EXACT PASS: vxm_2stage_checks=%0d head_reduce_pipe_checks=%0d", vxm_checks, hr_checks), UVM_LOW)
  endtask

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    if (mode == "full") begin
      run_chip_commercial_flow(vif1, 1);
    end else if (mode == "superlane2") begin
      run_chip_commercial_flow(vif2, 2);
    end else if (mode == "pipe_lockstep") begin
      run_pipe_lockstep_flow();
    end else begin
      `uvm_fatal("BAD_MODE", $sformatf("Unknown MODE=%s", mode))
    end
    `uvm_info("NEW_UVM_PASS", $sformatf("chip_commercial mode=%s PASSED", mode), UVM_LOW)
    phase.drop_objection(this);
  endtask
endclass

module chip_commercial_tb;
  logic clk = 1'b0;
  always #5 clk = ~clk;

  chip_comm_if     if1(clk);
  chip_comm_if     if2(clk);
  pipe_lockstep_if pif(clk);

  groq_lpu_chip_top #(
    .P_NUM_SUPERLANES (1),
    .P_MEM_BANKS      (4),
    .P_MEM_BANK_ID_W  (2),
    .P_MEM_ADDR_W     (3),
    .P_IMEM_DEPTH     (8),
    .P_VXM_PIPE_STAGE (1'b1)
  ) u_dut_sl1 (
    .clk                   (clk),
    .rst_n                 (if1.rst_n),
    .scan_mode_i           (if1.scan_mode),
    .csr_psel_i            (if1.psel),
    .csr_penable_i         (if1.penable),
    .csr_pwrite_i          (if1.pwrite),
    .csr_paddr_i           (if1.paddr),
    .csr_pwdata_i          (if1.pwdata),
    .csr_prdata_o          (if1.prdata),
    .csr_pready_o          (if1.pready),
    .csr_pslverr_o         (if1.pslverr),
    .irq_o                 (if1.irq),
    .dma_desc_push_valid_i (if1.dma_desc_valid),
    .dma_desc_push_data_i  (if1.dma_desc_data),
    .dma_desc_push_ready_o (if1.dma_desc_ready),
    .dma_payload_valid_i   (if1.dma_pay_valid),
    .dma_payload_data_i    (if1.dma_pay_data),
    .dma_payload_parity_i  (if1.dma_pay_parity),
    .dma_payload_ready_o   (if1.dma_pay_ready),
    .dma_superlane_mask_i  (if1.dma_sl_mask),
    .c2c_rx_ts1_seen_i     (if1.rx_ts1),
    .c2c_rx_ts2_seen_i     (if1.rx_ts2),
    .c2c_deskew_done_i     (if1.deskew_done),
    .c2c_retrain_req_i     (if1.retrain_req),
    .c2c_nack_req_i        (if1.nack_req_in),
    .c2c_nack_seq_i        (if1.nack_seq_in),
    .c2c_rx_tx_timestamp_i (if1.rx_ts),
    .c2c_rx_crc8_i         (if1.rx_crc8),
    .phy_rx_valid_i        (if1.phy_rx_valid),
    .phy_rx_frame_i        (if1.phy_rx_frame),
    .phy_tx_valid_o        (if1.phy_tx_valid),
    .phy_tx_frame_o        (if1.phy_tx_frame),
    .c2c_link_up_o         (if1.link_up),
    .c2c_replay_active_o   (if1.replay_active),
    .c2c_nack_req_o        (if1.nack_req_out),
    .c2c_nack_seq_o        (if1.nack_seq_out),
    .obs_east_valid_o      (if1.obs_east_v),
    .obs_east_data_o       (if1.obs_east_d),
    .obs_west_valid_o      (if1.obs_west_v),
    .obs_west_data_o       (if1.obs_west_d),
    .slice_halted_o        (if1.slice_halted),
    .fault_flags_o         (if1.fault_flags),
    .droop_bleed_mask_o    (if1.droop_bleed),
    .emerg_throttle_o      (if1.emerg_throttle)
  );

  groq_lpu_chip_top #(
    .P_NUM_SUPERLANES (2),
    .P_MEM_BANKS      (4),
    .P_MEM_BANK_ID_W  (2),
    .P_MEM_ADDR_W     (3),
    .P_IMEM_DEPTH     (8),
    .P_VXM_PIPE_STAGE (1'b1)
  ) u_dut_sl2 (
    .clk                   (clk),
    .rst_n                 (if2.rst_n),
    .scan_mode_i           (if2.scan_mode),
    .csr_psel_i            (if2.psel),
    .csr_penable_i         (if2.penable),
    .csr_pwrite_i          (if2.pwrite),
    .csr_paddr_i           (if2.paddr),
    .csr_pwdata_i          (if2.pwdata),
    .csr_prdata_o          (if2.prdata),
    .csr_pready_o          (if2.pready),
    .csr_pslverr_o         (if2.pslverr),
    .irq_o                 (if2.irq),
    .dma_desc_push_valid_i (if2.dma_desc_valid),
    .dma_desc_push_data_i  (if2.dma_desc_data),
    .dma_desc_push_ready_o (if2.dma_desc_ready),
    .dma_payload_valid_i   (if2.dma_pay_valid),
    .dma_payload_data_i    (if2.dma_pay_data),
    .dma_payload_parity_i  (if2.dma_pay_parity),
    .dma_payload_ready_o   (if2.dma_pay_ready),
    .dma_superlane_mask_i  (if2.dma_sl_mask),
    .c2c_rx_ts1_seen_i     (if2.rx_ts1),
    .c2c_rx_ts2_seen_i     (if2.rx_ts2),
    .c2c_deskew_done_i     (if2.deskew_done),
    .c2c_retrain_req_i     (if2.retrain_req),
    .c2c_nack_req_i        (if2.nack_req_in),
    .c2c_nack_seq_i        (if2.nack_seq_in),
    .c2c_rx_tx_timestamp_i (if2.rx_ts),
    .c2c_rx_crc8_i         (if2.rx_crc8),
    .phy_rx_valid_i        (if2.phy_rx_valid),
    .phy_rx_frame_i        (if2.phy_rx_frame),
    .phy_tx_valid_o        (if2.phy_tx_valid),
    .phy_tx_frame_o        (if2.phy_tx_frame),
    .c2c_link_up_o         (if2.link_up),
    .c2c_replay_active_o   (if2.replay_active),
    .c2c_nack_req_o        (if2.nack_req_out),
    .c2c_nack_seq_o        (if2.nack_seq_out),
    .obs_east_valid_o      (if2.obs_east_v),
    .obs_east_data_o       (if2.obs_east_d),
    .obs_west_valid_o      (if2.obs_west_v),
    .obs_west_data_o       (if2.obs_west_d),
    .slice_halted_o        (if2.slice_halted),
    .fault_flags_o         (if2.fault_flags),
    .droop_bleed_mask_o    (if2.droop_bleed),
    .emerg_throttle_o      (if2.emerg_throttle)
  );

  // VXM 1-stage vs 2-stage lockstep pair
  groq_vxm_slice #(.P_PIPE_STAGE(1'b0)) u_vxm_s1 (
    .clk(clk), .rst_n(pif.rst_n), .op_valid_i(pif.vxm_valid), .vxm_op_i(pif.vxm_op),
    .prec_mode_i(pif.vxm_prec), .quant_shift_i(pif.vxm_shift), .use_accum_32b_i(pif.vxm_use_acc),
    .stream_a_i(pif.vxm_a), .stream_b_i(pif.vxm_b), .stream_c_i(pif.vxm_c), .accum_32b_in_i(pif.vxm_acc_in),
    .stream_out_valid_o(pif.vxm0_v), .stream_out_data_o(pif.vxm0_d), .accum_32b_out_o(pif.vxm0_acc),
    .vxm_comb_data_o(), .reduce_sum_scalar_o(), .reduce_max_scalar_o(), .mul_gate_active_o(), .lut_gate_active_o()
  );

  groq_vxm_slice #(.P_PIPE_STAGE(1'b1)) u_vxm_s2 (
    .clk(clk), .rst_n(pif.rst_n), .op_valid_i(pif.vxm_valid), .vxm_op_i(pif.vxm_op),
    .prec_mode_i(pif.vxm_prec), .quant_shift_i(pif.vxm_shift), .use_accum_32b_i(pif.vxm_use_acc),
    .stream_a_i(pif.vxm_a), .stream_b_i(pif.vxm_b), .stream_c_i(pif.vxm_c), .accum_32b_in_i(pif.vxm_acc_in),
    .stream_out_valid_o(pif.vxm1_v), .stream_out_data_o(pif.vxm1_d), .accum_32b_out_o(pif.vxm1_acc),
    .vxm_comb_data_o(), .reduce_sum_scalar_o(), .reduce_max_scalar_o(), .mul_gate_active_o(), .lut_gate_active_o()
  );

  // HeadReduce Comb vs Pipelined ArgMax lockstep pair
  groq_head_reduce #(.ROWS(4), .P_PIPE_ARGMAX(1'b0)) u_hr_comb (
    .clk(clk), .rst_n(pif.rst_n), .valid_i(pif.hr_valid_i), .ready_o(pif.hr0_ready_o),
    .src_i(pif.hr_src_i), .tag_i(pif.hr_tag_i), .data_i(pif.hr_data_i),
    .valid_o(pif.hr0_valid_o), .ready_i(pif.hr_ready_i), .tile_o(pif.hr0_tile_o),
    .row_o(pif.hr0_row_o), .logits_o(pif.hr0_logits_o), .top1_o(pif.hr0_top1_o),
    .fault_o(pif.hr0_fault_o), .single_i(1'b0)
  );

  groq_head_reduce #(.ROWS(4), .P_PIPE_ARGMAX(1'b1)) u_hr_pipe (
    .clk(clk), .rst_n(pif.rst_n), .valid_i(pif.hr_valid_i), .ready_o(pif.hr1_ready_o),
    .src_i(pif.hr_src_i), .tag_i(pif.hr_tag_i), .data_i(pif.hr_data_i),
    .valid_o(pif.hr1_valid_o), .ready_i(pif.hr_ready_i), .tile_o(pif.hr1_tile_o),
    .row_o(pif.hr1_row_o), .logits_o(pif.hr1_logits_o), .top1_o(pif.hr1_top1_o),
    .fault_o(pif.hr1_fault_o), .single_i(1'b0)
  );

  initial begin
    uvm_config_db#(virtual chip_comm_if)::set(null, "*", "vif1", if1);
    uvm_config_db#(virtual chip_comm_if)::set(null, "*", "vif2", if2);
    uvm_config_db#(virtual pipe_lockstep_if)::set(null, "*", "pif", pif);
    run_test();
  end
endmodule
