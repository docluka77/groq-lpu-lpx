`timescale 1ns/1ps
`include "uvm_macros.svh"
import uvm_pkg::*;
import groq_pkg::*;

interface chip_comm_if (input logic clk, input logic host_clk);
  logic        rst_n;
  logic        host_rst_n;
  logic        scan_mode;

  logic mbist_blocks_issue;

  // APB3 CSR
  logic        psel, penable, pwrite;
  logic [11:0] paddr;
  logic [31:0] pwdata, prdata;
  logic        pready, pslverr, irq;

  // Native DMA
  logic        dma_desc_valid, dma_desc_ready;
  logic [127:0] dma_desc_data;
  logic        dma_pay_valid, dma_pay_ready;
  logic [127:0] dma_pay_data;
  logic [15:0] dma_pay_parity;
  logic [7:0]  dma_sl_mask;

  // AMBA AXI4-Stream Host Ingress (Dual-Clock CDC)
  logic        s_axis_tvalid, s_axis_tready;
  logic [127:0] s_axis_tdata;
  logic [15:0] s_axis_tkeep;
  logic        s_axis_tlast;
  logic [1:0]  s_axis_tuser;

  // Integrated LPX Disaggregated KV Ingress (FWHT-16 -> KV-Quant -> SRAM)
  logic        kv_in_ready, kv_pending;
  logic        kv_in_valid;
  logic [127:0] kv_in_lo, kv_in_hi;
  logic [1:0]  kv_in_bank;
  logic [2:0]  kv_in_addr;
  logic        kv_out_valid;
  logic [127:0] kv_out_vec;
  logic [7:0]  kv_out_scale;
  logic        kv_out_autoprom;

  // Integrated LPX OCP MXFP8/NVFP4 Dot Coprocessor
  logic        dot_valid_i, dot_accum_en, dot_accum_clear;
  logic [7:0]  dot_act_scale, dot_wt_scale;
  logic [127:0] dot_act_stream, dot_wt_stream;
  logic        dot_valid_o;
  logic [31:0] dot_fp32_o;
  logic signed [31:0] dot_accum_o;

  // Integrated LPX 8-Node EAGLE-2 Speculative Tree Verifier & Sampler
  logic        spec_valid_i, spec_rng_seed_step;
  logic [127:0] spec_logits, spec_token_ids;
  logic [23:0] spec_tree_parent;
  logic [63:0] spec_tree_draft_prob, spec_tree_target_prob, spec_tree_rand_u, spec_tree_draft_tok;
  logic [7:0]  spec_bonus_tok;
  logic        spec_valid_o;
  logic [7:0]  spec_selected_tok;
  logic [2:0]  spec_total_emitted, spec_kv_advance;
  logic [39:0] spec_committed_toks;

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
  logic [3:0] lane_east_v;
  logic [3:0][127:0] lane_east_d;
  logic [7:0]  slice_halted, droop_bleed;
  logic [12:0] fault_flags;
  logic        emerg_throttle;
endinterface

// Lockstep verification harness for 1-stage vs 2-stage VXM & HeadReduce
interface pipe_lockstep_if (input logic clk);
  logic         rst_n;
  logic         vxm_valid;
  logic [3:0]   vxm_op, vxm_prec;
  logic [2:0]   vxm_shift;
  logic         vxm_use_acc;
  logic [127:0] vxm_a, vxm_b, vxm_c;
  logic [511:0] vxm_acc_in;
  logic         vxm0_v, vxm1_v;
  logic [127:0] vxm0_d, vxm1_d;
  logic [511:0] vxm0_acc, vxm1_acc;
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
  virtual chip_comm_if     vif4;
  virtual chip_comm_if     vif_cdc;
  virtual pipe_lockstep_if pif;
  string mode = "full";

  localparam logic [11:0] REG_CHIP_ID           = 12'h000;
  localparam logic [11:0] REG_VERSION           = 12'h004;
  localparam logic [11:0] REG_CTRL              = 12'h008;
  localparam logic [11:0] REG_STATUS            = 12'h00C;
  localparam logic [11:0] REG_FAULT_STATUS      = 12'h010;
  localparam logic [11:0] REG_IRQ_ENABLE        = 12'h014;
  localparam logic [11:0] REG_IRQ_STATUS        = 12'h018;
  localparam logic [11:0] REG_DROOP_CFG         = 12'h028;
  localparam logic [11:0] REG_DROOP_THRESH      = 12'h02C;
  localparam logic [11:0] REG_DROOP_TELEM       = 12'h030;
  localparam logic [11:0] REG_EFUSE_REPAIR_W    = 12'h034;
  localparam logic [11:0] REG_ERR_INJ_MASK_0    = 12'h03C;
  localparam logic [11:0] REG_PERF_ACTIVE       = 12'h04C;
  localparam logic [11:0] REG_ECC_SEC_CNT       = 12'h050;
  localparam logic [11:0] REG_ECC_DED_CNT       = 12'h054;
  localparam logic [11:0] REG_DROOP_DMA_CNT     = 12'h058;
  localparam logic [11:0] REG_OBS_CTRL          = 12'h05C;
  localparam logic [11:0] REG_VXM_TELEM         = 12'h060;
  localparam logic [11:0] REG_WDT_CFG           = 12'h064;
  localparam logic [11:0] REG_WDT_LOAD          = 12'h068;
  localparam logic [11:0] REG_WDT_KICK          = 12'h06C;
  localparam logic [11:0] REG_LPX_CFG           = 12'h070;
  localparam logic [11:0] REG_PMU_STALL_CYC     = 12'h078;
  localparam logic [11:0] REG_PMU_ZERO_SKIP_TOT = 12'h07C;
  localparam logic [11:0] REG_PMU_KV_BLOCKS     = 12'h080;
  localparam logic [11:0] REG_PMU_KV_AUTOPROM   = 12'h084;
  localparam logic [11:0] REG_PMU_SPEC_TOKENS   = 12'h08C;
  localparam logic [11:0] REG_PMU_OVERLAP_BEATS = 12'h090;
  localparam logic [11:0] REG_LPX_STATUS        = 12'h094;
  localparam logic [11:0] REG_DOT_RESULT        = 12'h098;
  localparam logic [11:0] REG_SPEC_COMMIT_LO    = 12'h09C;
  localparam logic [11:0] REG_SPEC_COMMIT_HI    = 12'h0A0;

  function new(string name = "chip_commercial_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual chip_comm_if)::get(this, "", "vif1", vif1))
      `uvm_fatal("NO_VIF1", "Missing vif1")
    if (!uvm_config_db#(virtual chip_comm_if)::get(this, "", "vif2", vif2))
      `uvm_fatal("NO_VIF2", "Missing vif2")
    if (!uvm_config_db#(virtual chip_comm_if)::get(this, "", "vif4", vif4))
      `uvm_fatal("NO_VIF4", "Missing vif4")
    if (!uvm_config_db#(virtual chip_comm_if)::get(this, "", "vif_cdc", vif_cdc))
      `uvm_fatal("NO_VIF_CDC", "Missing vif_cdc")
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

    repeat (8) begin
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

  task automatic axis_send_beat(
    virtual chip_comm_if v,
    input logic [127:0] data,
    input logic         last,
    input logic [1:0]   user = 2'b00
  );
    @(negedge v.host_clk);
    v.s_axis_tvalid = 1'b1;
    v.s_axis_tdata  = data;
    v.s_axis_tkeep  = 16'hFFFF;
    v.s_axis_tlast  = last;
    v.s_axis_tuser  = user;
    forever begin
      @(posedge v.host_clk);
      if (v.s_axis_tready) break;
    end
    @(negedge v.host_clk);
    v.s_axis_tvalid = 1'b0;
    v.s_axis_tlast  = 1'b0;
    v.s_axis_tuser  = 2'b00;
  endtask

  task automatic init_chip_vif(virtual chip_comm_if v);
    v.rst_n                 = 1'b0;
    v.host_rst_n            = 1'b0;
    v.scan_mode             = 1'b0;
    v.psel                  = 1'b0;
    v.penable               = 1'b0;
    v.pwrite                = 1'b0;
    v.paddr                 = '0;
    v.pwdata                = '0;
    v.dma_desc_valid        = 1'b0;
    v.dma_desc_data         = '0;
    v.dma_pay_valid         = 1'b0;
    v.dma_pay_data          = '0;
    v.dma_pay_parity        = '0;
    v.dma_sl_mask           = 8'hFF;
    v.s_axis_tvalid         = 1'b0;
    v.s_axis_tdata          = '0;
    v.s_axis_tkeep          = 16'hFFFF;
    v.s_axis_tlast          = 1'b0;
    v.s_axis_tuser          = 2'b00;
    v.kv_in_valid           = 1'b0;
    v.kv_in_lo              = '0;
    v.kv_in_hi              = '0;
    v.kv_in_bank            = 2'd0;
    v.kv_in_addr            = 3'd0;
    v.dot_valid_i           = 1'b0;
    v.dot_accum_en          = 1'b0;
    v.dot_accum_clear       = 1'b0;
    v.dot_act_scale         = 8'd0;
    v.dot_wt_scale          = 8'd0;
    v.dot_act_stream        = '0;
    v.dot_wt_stream         = '0;
    v.spec_valid_i          = 1'b0;
    v.spec_rng_seed_step    = 1'b0;
    v.spec_logits           = '0;
    v.spec_token_ids        = '0;
    v.spec_tree_parent      = '0;
    v.spec_tree_draft_prob  = '0;
    v.spec_tree_target_prob = '0;
    v.spec_tree_rand_u      = '0;
    v.spec_tree_draft_tok   = '0;
    v.spec_bonus_tok        = 8'd0;
    v.rx_ts1                = 1'b1;
    v.rx_ts2                = 1'b1;
    v.deskew_done           = 1'b1;
    v.retrain_req           = 1'b0;
    v.nack_req_in           = 1'b0;
    v.nack_seq_in           = 2'd0;
    v.rx_ts                 = 16'd0;
    v.rx_crc8               = 8'd0;
    v.phy_rx_valid          = 1'b0;
    v.phy_rx_frame          = '0;
    repeat (6) @(posedge v.clk);
    v.rst_n      = 1'b1;
    v.host_rst_n = 1'b1;
    repeat (6) @(posedge v.clk);
  endtask

  task automatic run_chip_commercial_flow(virtual chip_comm_if v, int expected_superlanes);
    logic [31:0]  rdat;
    logic         serr;
    logic [127:0] test_vec, obs_cap;
    int           waited;
    bit           saw_obs;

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
    apb_write(v, REG_CTRL, 32'h0000_003C, serr);
    // Keep March C- active and request instruction execution on the same
    // APB transfer. A stale enable would leak a fetch or advance a PC.
    apb_write(v, REG_CTRL, 32'h0000_003D, serr);
    if (serr || v.mbist_blocks_issue !== 1'b1)
      `uvm_fatal("MBIST_ISSUE", "Dispatch was not blocked at CTRL completion")
    waited = 0;
    forever begin
      apb_read(v, REG_STATUS, rdat, serr);
      if (v.mbist_blocks_issue !== 1'b1)
        `uvm_fatal("MBIST_ISSUE", "Unexpected issue or PC change during MBIST")
      if (rdat[12]) break;
      waited++;
      if (waited > 600) `uvm_fatal("MBIST_TO", "MBIST timed out")
    end
    if (rdat[13]) `uvm_fatal("MBIST_FAIL", "MBIST reported failure on healthy SRAM")
    if (!v.irq)   `uvm_fatal("IRQ_MBIST", "Expected IRQ asserted on MBIST completion")
    apb_write(v, REG_CTRL, 32'h0000_001C, serr);
    apb_write(v, REG_IRQ_STATUS, 32'h0000_FFFF, serr);

    // 3. Configure eFuse Row-Repair on West Bank 0 Addr 2 & DMA-load SRAM + IMEM
    apb_write(v, REG_EFUSE_REPAIR_W, 32'h0000_0021, serr);
    test_vec = 128'h1122_3344_5566_7788_99AA_BBCC_DDEE_FF01;
    dma_send_single(v, 2'b01, 3'd0, 16'd2, {16'd0, test_vec}, 1'b1);
    apb_read(v, REG_FAULT_STATUS, rdat, serr);
    if (!rdat[8]) `uvm_fatal("DMA_PAR", $sformatf("Expected dma_parity_err bit[8], got 0x%08x", rdat))

    // 2-FF synchronized soft-reset: verify FAULT_STATUS survives soft-reset!
    apb_write(v, REG_CTRL, 32'h0000_001E, serr);
    repeat (4) @(posedge v.clk);
    apb_read(v, REG_FAULT_STATUS, rdat, serr);
    if (!rdat[8]) `uvm_fatal("SOFT_RST_LOG", "FAULT_STATUS lost across core soft-reset!")
    apb_write(v, REG_FAULT_STATUS, 32'h0000_1FFF, serr);
    apb_write(v, REG_IRQ_STATUS, 32'h0000_FFFF, serr);
    apb_write(v, REG_CTRL, 32'h0000_001C, serr);
    repeat (5) @(posedge v.clk);

    dma_send_single(v, 2'b01, 3'd0, 16'd2, {16'd0, test_vec}, 1'b0);

    // Overwrite one lane at a time. The shared VLIW read below must observe
    // four independent values after ECC correction, with lane 0 unchanged.
    if (expected_superlanes == 4) begin
      for (int lane = 1; lane < 4; lane++) begin
        v.dma_sl_mask = 8'd1 << lane;
        dma_send_single(v, 2'b01, 3'd0, 16'd2, {16'd0, test_vec ^ 128'(lane)}, 1'b0);
      end
      v.dma_sl_mask = '1;
    end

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

    apb_write(v, REG_OBS_CTRL, {25'd0, 4'd0, 3'd2}, serr);
    apb_write(v, REG_ERR_INJ_MASK_0, 32'h0000_0020, serr);
    apb_write(v, REG_CTRL, 32'h0000_005D, serr);

    saw_obs = 1'b0;
    obs_cap = '0;
    repeat (20) begin
      @(posedge v.clk);
      #1;
      if (v.obs_east_v && !saw_obs) begin
        saw_obs = 1'b1;
        obs_cap = v.obs_east_d;
        if (expected_superlanes == 4) begin
          for (int lane = 0; lane < 4; lane++) begin
            if (v.lane_east_v[lane] !== 1'b1 ||
                v.lane_east_d[lane] !== (test_vec ^ 128'(lane)))
              `uvm_fatal("SL_ISOLATION", $sformatf("Lane %0d read %032x",lane,v.lane_east_d[lane]))
          end
          `uvm_info("SL_ISOLATION", "Four masked DMA destinations verified on a shared 144b instruction", UVM_LOW)
        end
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

    // 4. Inject Double-Bit ECC Error (DED) + Registered Droop Emergency Threshold Check
    apb_write(v, REG_CTRL, 32'h0000_001E, serr);
    repeat (4) @(posedge v.clk);
    apb_write(v, REG_FAULT_STATUS, 32'h0000_1FFF, serr);
    apb_write(v, REG_ERR_INJ_MASK_0, 32'h0000_0003, serr);
    apb_write(v, REG_DROOP_THRESH, 32'd900, serr);
    apb_write(v, REG_CTRL, 32'h0000_001C, serr);
    repeat (5) @(posedge v.clk);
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
    repeat (16) @(posedge v.clk);

    apb_read(v, REG_FAULT_STATUS, rdat, serr);
    if (!rdat[1]) `uvm_fatal("ECC_DED", $sformatf("Expected DED fault bit[1], got 0x%08x", rdat))
    if (!rdat[9]) `uvm_fatal("DROOP_EMERG", $sformatf("Expected droop_emerg fault bit[9], got 0x%08x", rdat))
    apb_read(v, REG_ECC_DED_CNT, rdat, serr);
    if (rdat < 1) `uvm_fatal("ECC_DED_CNT", "Expected ECC_DED_CNT >= 1")
    apb_read(v, REG_DROOP_TELEM, rdat, serr);
    `uvm_info("CHIP_COMMERCIAL", $sformatf(
      "SL=%0d PASS: ID=GRQ3 MBIST=PASS eFuse=PASS DMA_PAR=PASS SECDED_HEAL=PASS DED=PASS DROOP_VDD=%0dmV TEMP=%0dC SOFT_RST=PASS",
      expected_superlanes, rdat[11:0], rdat[27:20]), UVM_LOW)

    // 5. Self-loop at PC 0. East stream 3 has five zero bytes and west
    // stream 9 has two. Stopping issue selects east 0 on both MXMs.
    init_chip_vif(v);
    dma_send_single(v, 2'b01, 0, 0, {16'd0, 40'd0, {11{8'h80}}});
    dma_send_single(v, 2'b10, 0, 0, {16'd0, 16'd0, {14{8'h13}}});
    for (int s = 0; s < NUM_SLICES; s++) begin
      groq_vliw_instr_t ins;
      ins = '0;
      ins.target_slice = 4'(s);
      ins.icu_op = ICU_JUMP_IMM;
      case (s)
        SLICE_MEM_W: begin ins.mem_op = MEM_READ_EAST; ins.dst_stream = 3; end
        SLICE_MEM_E: begin ins.mem_op = MEM_READ_WEST; ins.dst_stream = 9; ins.dst_dir_west = 1; end
        SLICE_MXM_W: ins.src_stream_a = 5'd3;
        SLICE_MXM_E: ins.src_stream_a = 5'd25;
        default: ins.icu_op = ICU_HALT;
      endcase
      dma_send_single(v, 2'b00, s[2:0], 0, ins);
    end
    apb_write(v, REG_CTRL, 32'h1D, serr);
    repeat (12) @(posedge v.clk);
    apb_read(v, REG_VXM_TELEM, rdat, serr);
    if (serr || rdat[31:24] !== 8'd7) `uvm_fatal("ZERO_ACTIVE", $sformatf("VXM_TELEM=%08h", rdat))
    apb_read(v, REG_PMU_ZERO_SKIP_TOT, rdat, serr);
    if (serr || !rdat) `uvm_fatal("ZERO_PMU", "No active zero-skip events")
    apb_write(v, REG_CTRL, 32'h1C, serr);
    apb_read(v, REG_VXM_TELEM, rdat, serr);
    if (serr || rdat[31:24] !== 8'd32) `uvm_fatal("ZERO_IDLE", $sformatf("VXM_TELEM=%08h", rdat))
    apb_read(v, REG_PMU_ZERO_SKIP_TOT, rdat, serr);
    `uvm_info("ZERO_SKIP", $sformatf("SL=%0d active=7 idle=32 stopped_total=%0d", expected_superlanes, rdat), UVM_LOW)
  endtask

  // ===========================================================================
  // NEW Commercial LPX SoC Integration Suite (9504):
  //   A) Bank-Level Non-Blocking DMA-Compute Overlap + Same-Bank Conflict Stall
  //   B) Integrated FWHT-16 -> C2C KV Quantizer (P_PIPE=1, CSR=131) -> SRAM
  //   C) Integrated OCP MXFP8/NVFP4 Microscaling Dot Coprocessor
  //   D) Integrated 8-Node EAGLE-2 Speculative Decode Tree Verifier
  //   E) Hardware Watchdog Timer (WDT) Kick + Deadlock Fault + Soft-Reset Recovery
  // ===========================================================================
  task automatic run_lpx_soc_integrated_flow(virtual chip_comm_if v);
    logic [31:0]  rdat, lpx_cfg;
    logic         serr;
    logic [127:0] desc, exp_kv0, exp_kv1, cap0, cap1;
    int           kv_seen, obs_cnt, sent_beats;

    init_chip_vif(v);

    // -------------------------------------------------------------------------
    // Phase A: Bank-Level Non-Blocking DMA-Compute Overlap & Conflict Guard
    // -------------------------------------------------------------------------
    apb_read(v, REG_LPX_CFG, lpx_cfg, serr);
    if (serr || lpx_cfg[15:8] !== 8'd131)
      `uvm_fatal("LPX_CFG_RST", $sformatf("Expected default KV thresh=131, got 0x%08x", lpx_cfg))
    // Enable bank-level non-blocking DMA overlap (bit 0)
    apb_write(v, REG_LPX_CFG, lpx_cfg | 32'h0000_0001, serr);

    // Preload West Bank 0 Addr 0 sentinel
    dma_send_single(v, 2'b01, 3'd0, 16'd0, {16'd0, 128'hA5A5_5A5A_1234_5678_9ABC_DEF0_CAFE_BABE}, 1'b0);

    // Load 6-cycle Bank-0 read loop on Slice 1 (SLICE_MEM_W), HALT at PC 6
    for (int s = 0; s < 8; s++) begin
      for (int pc = 0; pc < 6; pc++) begin
        logic [143:0] ins;
        ins = (s == SLICE_MEM_W) ? mk_vliw(4'(s), ICU_NOP, MEM_READ_EAST, 5'd0, 1'b0, 16'd0)
                                 : mk_vliw(4'(s), ICU_NOP, MEM_NOP, 5'd0, 1'b0, 16'd0);
        dma_send_single(v, 2'b00, s[2:0], pc[15:0], ins, 1'b0);
      end
      dma_send_single(v, 2'b00, s[2:0], 16'd6, mk_vliw(4'(s), ICU_HALT, MEM_NOP, 5'd0, 1'b0, 16'd0), 1'b0);
    end

    // Push 4-beat burst DMA descriptor targeting West Bank 1 Addr 0..3 BEFORE enabling ICU
    desc        = '0;
    desc[1:0]   = 2'b01; // SRAM_W
    desc[4:2]   = 3'd1;  // Bank 1 (distinct from VLIW Bank 0!)
    desc[23:8]  = 16'd0;
    desc[31:24] = 8'd1;
    desc[39:32] = 8'd4;  // 4 beats
    @(negedge v.clk);
    v.dma_desc_valid = 1'b1;
    v.dma_desc_data  = desc;
    @(posedge v.clk);
    @(negedge v.clk);
    v.dma_desc_valid = 1'b0;

    // Launch VLIW core while DMA descriptor is active (overlap_en=1 allows concurrent execution!)
    apb_write(v, REG_CTRL, 32'h0000_001D, serr);
    sent_beats = 0;
    repeat (12) begin
      logic [127:0] beat_d;
      beat_d = {32'hDEAD_0000 | sent_beats, 32'hBEEF_0000 | sent_beats, 64'h0123_4567_89AB_CDEF};
      @(negedge v.clk);
      if (sent_beats < 4) begin
        v.dma_pay_valid  = 1'b1;
        v.dma_pay_data   = beat_d;
        v.dma_pay_parity = calc_parity(beat_d);
      end else begin
        v.dma_pay_valid  = 1'b0;
      end
      @(posedge v.clk);
      if (v.dma_pay_valid && v.dma_pay_ready) sent_beats++;
    end
    @(negedge v.clk);
    v.dma_pay_valid = 1'b0;
    if (sent_beats != 4) `uvm_fatal("OVL_BEATS", $sformatf("Expected 4 overlapped beats, sent %0d", sent_beats))

    apb_read(v, REG_PMU_OVERLAP_BEATS, rdat, serr);
    if (rdat < 4) `uvm_fatal("PMU_OVL", $sformatf("Expected PMU_OVERLAP_BEATS >= 4, got %0d", rdat))
    apb_read(v, REG_FAULT_STATUS, rdat, serr);
    if (rdat[2]) `uvm_fatal("OVL_CONF", "Unexpected bank_conflict during distinct-bank DMA overlap!")

    // Same-bank conflict auto-stall check: restart VLIW on Bank 0 and target DMA at Bank 0!
    apb_write(v, REG_CTRL, 32'h0000_001E, serr);
    repeat (4) @(posedge v.clk);
    apb_write(v, REG_CTRL, 32'h0000_001C, serr);
    repeat (5) @(posedge v.clk);
    for (int s = 0; s < 8; s++) begin
      for (int pc = 0; pc < 6; pc++) begin
        logic [143:0] ins;
        ins = (s == SLICE_MEM_W) ? mk_vliw(4'(s), ICU_NOP, MEM_READ_EAST, 5'd0, 1'b0, 16'd0)
                                 : mk_vliw(4'(s), ICU_NOP, MEM_NOP, 5'd0, 1'b0, 16'd0);
        dma_send_single(v, 2'b00, s[2:0], pc[15:0], ins, 1'b0);
      end
      dma_send_single(v, 2'b00, s[2:0], 16'd6, mk_vliw(4'(s), ICU_HALT, MEM_NOP, 5'd0, 1'b0, 16'd0), 1'b0);
    end
    desc        = '0;
    desc[1:0]   = 2'b01;
    desc[4:2]   = 3'd0; // Bank 0 (CONFLICTS with VLIW Bank 0!)
    desc[23:8]  = 16'd1;
    desc[31:24] = 8'd1;
    desc[39:32] = 8'd1;
    @(negedge v.clk);
    v.dma_desc_valid = 1'b1;
    v.dma_desc_data  = desc;
    @(posedge v.clk);
    @(negedge v.clk);
    v.dma_desc_valid = 1'b0;
    apb_write(v, REG_CTRL, 32'h0000_001D, serr);
    sent_beats = 0;
    repeat (20) begin
      logic [127:0] beat_d;
      beat_d = 128'hFACE_FEED_1111_2222_3333_4444_5555_6666;
      @(negedge v.clk);
      v.dma_pay_valid  = (sent_beats == 0);
      v.dma_pay_data   = beat_d;
      v.dma_pay_parity = calc_parity(beat_d);
      @(posedge v.clk);
      if (v.dma_pay_valid && v.dma_pay_ready) sent_beats++;
    end
    @(negedge v.clk);
    v.dma_pay_valid = 1'b0;
    if (sent_beats != 1) `uvm_fatal("CONF_DONE", "Same-bank DMA beat failed to drain after VLIW halt!")
    apb_read(v, REG_PMU_STALL_CYC, rdat, serr);
    if (rdat < 1) `uvm_fatal("CONF_STALL", $sformatf("Expected PMU_STALL_CYC >= 1 on same-bank conflict, got %0d", rdat))
    apb_read(v, REG_FAULT_STATUS, rdat, serr);
    if (rdat[2]) `uvm_fatal("CONF_ERR", "Same-bank guard leaked a bank_conflict!")

    // -------------------------------------------------------------------------
    // Phase B: Integrated Disaggregated KV Ingress (FWHT-16 -> KV-Quant -> SRAM)
    // -------------------------------------------------------------------------
    apb_write(v, REG_CTRL, 32'h0000_001E, serr);
    repeat (4) @(posedge v.clk);
    apb_write(v, REG_CTRL, 32'h0000_001C, serr);
    repeat (5) @(posedge v.clk);

    kv_seen = 0;
    exp_kv0 = '0;
    exp_kv1 = '0;
    // Cycle 0: Outlier KV block (Lane 0 = BF16 +256.0 = 16'h4380 -> post-FWHT ~64 >= 16 -> AutoPromote!)
    @(negedge v.clk);
    v.kv_in_valid = 1'b1;
    v.kv_in_lo    = {{7{16'h3F80}}, 16'h4380};
    v.kv_in_hi    = {8{16'h3F80}};
    v.kv_in_bank  = 2'd2;
    v.kv_in_addr  = 3'd0;
    @(posedge v.clk);
    if (v.kv_in_ready !== 1'b1) `uvm_fatal("KV_READY", "Uncontended KV beat 0 stalled")
    // Cycle 1: Normal KV block (all 16 lanes = BF16 +2.0 = 16'h4000 -> post-FWHT +8 < 16 -> 4x NVFP4!)
    @(negedge v.clk);
    v.kv_in_valid = 1'b1;
    v.kv_in_lo    = {8{16'h4000}};
    v.kv_in_hi    = {8{16'h4000}};
    v.kv_in_bank  = 2'd2;
    v.kv_in_addr  = 3'd1;
    @(posedge v.clk);
    if (v.kv_in_ready !== 1'b1) `uvm_fatal("KV_READY", "Uncontended KV beat 1 stalled")
    @(negedge v.clk);
    v.kv_in_valid = 1'b0;

    repeat (10) begin
      @(posedge v.clk);
      #1;
      if (v.kv_out_valid) begin
        if (kv_seen == 0) begin
          if (!v.kv_out_autoprom) `uvm_fatal("KV_AP0", "Outlier KV block did not auto-promote to MXINT8!")
          exp_kv0 = v.kv_out_vec;
        end else if (kv_seen == 1) begin
          if (v.kv_out_autoprom) `uvm_fatal("KV_AP1", "Normal KV block spuriously auto-promoted!")
          exp_kv1 = v.kv_out_vec;
        end
        kv_seen++;
      end
    end
    if (v.kv_pending !== 1'b0) `uvm_fatal("KV_DRAIN", "KV writes did not drain")
    if (kv_seen != 2) `uvm_fatal("KV_CNT", $sformatf("Expected 2 KV outputs, saw %0d", kv_seen))

    apb_read(v, REG_PMU_KV_BLOCKS, rdat, serr);
    if (rdat !== 32'd2) `uvm_fatal("PMU_KV_BLK", $sformatf("Expected PMU_KV_BLOCKS=2, got %0d", rdat))
    apb_read(v, REG_PMU_KV_AUTOPROM, rdat, serr);
    if (rdat !== 32'd1) `uvm_fatal("PMU_KV_AP", $sformatf("Expected PMU_KV_AUTOPROM=1, got %0d", rdat))

    // Read both quantized KV rows back from West Bank 2 Addr 0 & 1 via VLIW stream fabric!
    for (int s = 0; s < 8; s++) begin
      logic [143:0] b0, b1, b2;
      if (s == SLICE_MEM_W) begin
        b0 = mk_vliw(4'(s), ICU_NOP, MEM_READ_EAST, 5'd0, 1'b0, 16'd16); // Bank 2 Addr 0
        b1 = mk_vliw(4'(s), ICU_NOP, MEM_READ_EAST, 5'd0, 1'b0, 16'd17); // Bank 2 Addr 1
        b2 = mk_vliw(4'(s), ICU_HALT, MEM_NOP, 5'd0, 1'b0, 16'd0);
      end else begin
        b0 = mk_vliw(4'(s), ICU_NOP_DELAY, MEM_NOP, 5'd0, 1'b0, 16'd0, 16'd3);
        b1 = mk_vliw(4'(s), ICU_HALT, MEM_NOP, 5'd0, 1'b0, 16'd0);
        b2 = mk_vliw(4'(s), ICU_HALT, MEM_NOP, 5'd0, 1'b0, 16'd0);
      end
      dma_send_single(v, 2'b00, s[2:0], 16'd0, b0, 1'b0);
      dma_send_single(v, 2'b00, s[2:0], 16'd1, b1, 1'b0);
      dma_send_single(v, 2'b00, s[2:0], 16'd2, b2, 1'b0);
    end
    apb_write(v, REG_OBS_CTRL, {25'd0, 4'd0, 3'd2}, serr);
    apb_write(v, REG_CTRL, 32'h0000_001D, serr);
    obs_cnt = 0;
    cap0 = '0; cap1 = '0;
    repeat (16) begin
      @(posedge v.clk);
      #1;
      if (v.obs_east_v) begin
        if (obs_cnt == 0) cap0 = v.obs_east_d;
        else if (obs_cnt == 1) cap1 = v.obs_east_d;
        obs_cnt++;
      end
    end
    if (obs_cnt < 2 || cap0 !== exp_kv0 || cap1 !== exp_kv1)
      `uvm_fatal("KV_SRAM_RB", $sformatf("KV SRAM readback mismatch! cnt=%0d cap0=%032x exp0=%032x cap1=%032x exp1=%032x",
                                        obs_cnt, cap0, exp_kv0, cap1, exp_kv1))

    // -------------------------------------------------------------------------
    // Phase C: Integrated OCP MXFP8/NVFP4 Microscaling Dot Coprocessor
    // -------------------------------------------------------------------------
    @(negedge v.clk);
    v.dot_valid_i     = 1'b1;
    v.dot_accum_en    = 1'b1;
    v.dot_accum_clear = 1'b1;
    v.dot_act_scale   = 8'h38; // E4M3 1.0
    v.dot_wt_scale    = 8'h38; // E4M3 1.0
    v.dot_act_stream  = {32{4'h2}}; // 32 x +1.0
    v.dot_wt_stream   = {32{4'h2}}; // 32 x +1.0
    @(posedge v.clk);
    @(negedge v.clk);
    v.dot_valid_i     = 1'b0;
    repeat (4) @(posedge v.clk);
    apb_read(v, REG_DOT_RESULT, rdat, serr);
    if (rdat !== 32'h4300_0000)
      `uvm_fatal("LPX_DOT", $sformatf("Expected NVFP4 dot FP32=0x43000000 (128.0 raw 4x = 32.0), got 0x%08x", rdat))

    // -------------------------------------------------------------------------
    // Phase D: Integrated 8-Node EAGLE-2 Speculative Decode Tree Verifier
    // -------------------------------------------------------------------------
    @(negedge v.clk);
    v.spec_valid_i          = 1'b1;
    v.spec_tree_parent      = {3'd3, 3'd2, 3'd1, 3'd3, 3'd2, 3'd1, 3'd0, 3'd0};
    v.spec_tree_draft_prob  = {8'd200, 8'd200, 8'd200, 8'd200, 8'd200, 8'd100, 8'd100, 8'd100};
    v.spec_tree_target_prob = {8'd10,  8'd10,  8'd10,  8'd10,  8'd10,  8'd200, 8'd200, 8'd200};
    v.spec_tree_rand_u      = {8'd250, 8'd250, 8'd250, 8'd250, 8'd250, 8'd50,  8'd50,  8'd50};
    v.spec_tree_draft_tok   = {8'h27, 8'h16, 8'hF5, 8'hE4, 8'hD3, 8'hC2, 8'hB1, 8'hA0};
    v.spec_bonus_tok        = 8'h77;
    @(posedge v.clk);
    @(negedge v.clk);
    v.spec_valid_i          = 1'b0;
    // The input was sampled on edge N. The pipelined result retires on N+10.
    repeat (10) begin
      if (v.spec_valid_o !== 1'b0) `uvm_fatal("LPX_SPEC_EARLY", "Early speculative result")
      @(negedge v.clk);
    end
    if (v.spec_valid_o !== 1'b1 || v.spec_committed_toks !== 40'h00_77C2_B1A0 ||
        v.spec_total_emitted !== 3'd4 || v.spec_kv_advance !== 3'd3)
      `uvm_fatal("LPX_SPEC_RETIRE", "Missing or incorrect speculative result at N+10")
    @(negedge v.clk);
    if (v.spec_valid_o !== 1'b0) `uvm_fatal("LPX_SPEC_DUP", "Repeated speculative result")
    apb_read(v, REG_PMU_SPEC_TOKENS, rdat, serr);
    if (rdat !== 32'd4) `uvm_fatal("LPX_SPEC_CNT", $sformatf("Expected 4 committed spec tokens, got %0d", rdat))
    apb_read(v, REG_SPEC_COMMIT_LO, rdat, serr);
    if (rdat !== 32'h77C2_B1A0) `uvm_fatal("LPX_SPEC_LO", $sformatf("Expected 0x77C2B1A0, got 0x%08x", rdat))
    apb_read(v, REG_SPEC_COMMIT_HI, rdat, serr);
    if (rdat[10:8] !== 3'd3) `uvm_fatal("LPX_SPEC_ADV", $sformatf("Expected kv_ring_advance=3, got %0d", rdat[10:8]))

    // -------------------------------------------------------------------------
    // Phase E: Hardware Watchdog Timer (WDT) Kick + Deadlock Fault + Recovery
    // -------------------------------------------------------------------------
    apb_write(v, REG_CTRL, 32'h0000_001E, serr);
    repeat (4) @(posedge v.clk);
    apb_write(v, REG_FAULT_STATUS, 32'h0000_1FFF, serr);
    apb_write(v, REG_IRQ_STATUS, 32'h0000_FFFF, serr);
    apb_write(v, REG_CTRL, 32'h0000_001C, serr);
    repeat (5) @(posedge v.clk);

    for (int s = 0; s < 8; s++) begin
      dma_send_single(v, 2'b00, s[2:0], 16'd0, mk_vliw(4'(s), ICU_NOP_DELAY, MEM_NOP, 5'd0, 1'b0, 16'd0, 16'd500), 1'b0);
      dma_send_single(v, 2'b00, s[2:0], 16'd1, mk_vliw(4'(s), ICU_HALT, MEM_NOP, 5'd0, 1'b0, 16'd0), 1'b0);
    end
    apb_write(v, REG_IRQ_ENABLE, 32'h0000_FFFF, serr);
    apb_write(v, REG_WDT_LOAD, 32'd24, serr);
    apb_write(v, REG_WDT_CFG, 32'd1, serr);
    apb_write(v, REG_CTRL, 32'h0000_001D, serr);
    repeat (12) @(posedge v.clk);
    apb_write(v, REG_WDT_KICK, 32'd1, serr); // Kick prevents spurious expiry!
    repeat (10) @(posedge v.clk);
    apb_read(v, REG_FAULT_STATUS, rdat, serr);
    if (rdat[12]) `uvm_fatal("WDT_SPUR", "WDT fired despite active software kick!")

    // Now simulate hang (stop kicking) -> must fire WDT fault bit[12] & IRQ[15]
    repeat (32) @(posedge v.clk);
    apb_read(v, REG_FAULT_STATUS, rdat, serr);
    if (!rdat[12]) `uvm_fatal("WDT_MISS", $sformatf("Expected WDT fault bit[12], got 0x%08x", rdat))
    apb_read(v, REG_IRQ_STATUS, rdat, serr);
    if (!rdat[15] || !v.irq) `uvm_fatal("WDT_IRQ", $sformatf("Expected WDT IRQ[15], got 0x%08x irq=%0b", rdat, v.irq))
    apb_read(v, REG_LPX_STATUS, rdat, serr);
    if (!rdat[13]) `uvm_fatal("WDT_EXP", "Expected wdt_expired bit[13] in REG_LPX_STATUS!")

    // Recover via 2-FF synchronized soft-reset: FAULT_STATUS[12] must persist while wdt_expired clears!
    apb_write(v, REG_CTRL, 32'h0000_001E, serr);
    repeat (4) @(posedge v.clk);
    apb_read(v, REG_FAULT_STATUS, rdat, serr);
    if (!rdat[12]) `uvm_fatal("WDT_LOG_LOST", "WDT fault log lost across soft-reset!")
    apb_read(v, REG_LPX_STATUS, rdat, serr);
    if (rdat[13]) `uvm_fatal("WDT_STUCK", "wdt_expired did not clear on soft-reset!")

    `uvm_info("LPX_SOC_INT",
      "ALL 5 PHASES PASS: BankOverlap=PASS ConflictStall=PASS FWHT16+KV_AutoProm_SRAM=PASS NVFP4_Dot=PASS EAGLE2_Spec=PASS WDT_Recovery=PASS",
      UVM_LOW)
  endtask

  // ===========================================================================
  // NEW True Dual-Clock Asynchronous AMBA AXI4-Stream CDC Suite (9505):
  //   host_clk (142.9 MHz) -> groq_async_fifo_cdc -> core_clk (333.3 MHz)
  // ===========================================================================
  task automatic run_async_axis_cdc_flow(virtual chip_comm_if v);
    logic [31:0]  rdat;
    logic         serr;
    logic [127:0] desc, burst_exp [0:3], cap [0:3];
    int           cap_cnt;

    init_chip_vif(v);
    repeat (6) @(posedge v.host_clk);

    // 1. Send 1-beat AXI-S packet with parity-fault injection (tuser[1]=1) across async CDC
    desc        = '0;
    desc[1:0]   = 2'b01; // SRAM_W
    desc[4:2]   = 3'd0;
    desc[23:8]  = 16'd0;
    desc[31:24] = 8'd1;
    desc[39:32] = 8'd1;
    axis_send_beat(v, desc, 1'b0, 2'b00);
    axis_send_beat(v, 128'hBAD0_BAD0_1111_2222_3333_4444_5555_6666, 1'b1, 2'b10); // inject parity err
    repeat (16) @(posedge v.clk);
    apb_read(v, REG_FAULT_STATUS, rdat, serr);
    if (!rdat[8]) `uvm_fatal("AXIS_PAR", $sformatf("Expected dma_parity_err via async AXI-S, got 0x%08x", rdat))

    // Soft-reset core & clear fault log
    apb_write(v, REG_CTRL, 32'h0000_001E, serr);
    repeat (4) @(posedge v.clk);
    apb_write(v, REG_FAULT_STATUS, 32'h0000_1FFF, serr);
    apb_write(v, REG_CTRL, 32'h0000_001C, serr);
    repeat (6) @(posedge v.clk);

    // 2. Send 4-beat burst AXI-S packet (1 desc + 4 payloads) into West Bank 0 Addr 0..3 across async CDC!
    desc        = '0;
    desc[1:0]   = 2'b01;
    desc[4:2]   = 3'd0;
    desc[23:8]  = 16'd0;
    desc[31:24] = 8'd1;
    desc[39:32] = 8'd4;
    axis_send_beat(v, desc, 1'b0, 2'b00);
    for (int i = 0; i < 4; i++) begin
      burst_exp[i] = {32'hCDC0_0000 | i, 32'hAA55_1230 | i, 64'hFEDC_BA98_7654_3210 ^ {60'd0, i[3:0]}};
      if (i == 2) repeat (2) @(posedge v.host_clk); // inject host-side tvalid bubble!
      axis_send_beat(v, burst_exp[i], (i == 3), 2'b00);
    end

    // 3. Load 4-read VLIW program into IMEM via async AXI-S packets!
    for (int s = 0; s < 8; s++) begin
      for (int pc = 0; pc < 5; pc++) begin
        logic [143:0] ins;
        if (pc < 4 && s == SLICE_MEM_W)
          ins = mk_vliw(4'(s), ICU_NOP, MEM_READ_EAST, 5'd0, 1'b0, pc[15:0]);
        else if (pc < 4)
          ins = mk_vliw(4'(s), ICU_NOP, MEM_NOP, 5'd0, 1'b0, 16'd0);
        else
          ins = mk_vliw(4'(s), ICU_HALT, MEM_NOP, 5'd0, 1'b0, 16'd0);
        desc        = '0;
        desc[1:0]   = 2'b00; // IMEM
        desc[4:2]   = s[2:0];
        desc[23:8]  = pc[15:0];
        desc[31:24] = 8'd1;
        desc[39:32] = 8'd1;
        desc[71:56] = ins[143:128];
        axis_send_beat(v, desc, 1'b0, 2'b00);
        axis_send_beat(v, ins[127:0], 1'b1, 2'b00);
      end
    end

    // Wait for async CDC FIFO + DMA to drain completely
    repeat (30) @(posedge v.clk);
    apb_read(v, REG_DROOP_DMA_CNT, rdat, serr);
    if (rdat[31:16] < 44) `uvm_fatal("AXIS_BEATS", $sformatf("Expected >=44 async CDC DMA beats, got %0d", rdat[31:16]))

    // 4. Execute VLIW core on core_clk and check all 4 SRAM words stream out bit-exactly!
    apb_write(v, REG_OBS_CTRL, {25'd0, 4'd0, 3'd2}, serr);
    apb_write(v, REG_CTRL, 32'h0000_001D, serr);
    cap_cnt = 0;
    repeat (20) begin
      @(posedge v.clk);
      #1;
      if (v.obs_east_v && cap_cnt < 4) begin
        cap[cap_cnt] = v.obs_east_d;
        cap_cnt++;
      end
    end
    if (cap_cnt != 4) `uvm_fatal("AXIS_OBS_CNT", $sformatf("Expected 4 stream words, saw %0d", cap_cnt))
    for (int i = 0; i < 4; i++) begin
      if (cap[i] !== burst_exp[i])
        `uvm_fatal("AXIS_MIS", $sformatf("Async CDC beat[%0d] mismatch: got=%032x exp=%032x", i, cap[i], burst_exp[i]))
    end
    `uvm_info("ASYNC_AXIS_CDC",
      "PASS: host_clk(142.9MHz) -> Gray-CDC -> core_clk(333.3MHz) 44 beats + 4-word burst readback 100% BIT-EXACT (0 errors)",
      UVM_LOW)
  endtask

  task automatic run_pipe_lockstep_flow();
    logic         exp_v_q;
    logic [127:0] exp_d_q;
    logic [511:0] exp_acc_q;
    int           vxm_checks = 0;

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

    for (int tile = 0; tile < 4; tile++) begin
      for (int row = 0; row < 4; row++) begin
        for (int pl = 0; pl < 3; pl++) begin
          logic [7:0][127:0] beat_data;
          for (int s = 0; s < 8; s++) begin
            for (int w = 0; w < 4; w++) beat_data[s][w*32 +: 32] = $urandom();
          end
          @(negedge pif.clk);
          pif.hr_valid_i = 8'hFF;
          for (int s = 0; s < 8; s++) begin
            pif.hr_src_i[(s+1)%8]  = s[2:0];
            pif.hr_tag_i[(s+1)%8]  = {19'd0, tile[3:0], row[6:0], pl[1:0]};
            pif.hr_data_i[(s+1)%8] = beat_data[s];
          end
          pif.hr_ready_i = 1'b1;
          #1;
          if (pif.hr0_valid_o && pif.hr_ready_i)
            q0.push_back('{pif.hr0_tile_o, pif.hr0_row_o, pif.hr0_top1_o, pif.hr0_logits_o});
          @(posedge pif.clk);
          #1;
          if (pif.hr1_valid_o && pif.hr_ready_i)
            q1.push_back('{pif.hr1_tile_o, pif.hr1_row_o, pif.hr1_top1_o, pif.hr1_logits_o});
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

  // 9507. One nonzero lane, all other lanes zero. Values are native DOT
  // outputs (Q10 FP8, 4x FP4), not rescaled floating-point model values.
  typedef struct packed {
    logic [7:0] a, opposite, w, scale;
    logic signed [31:0] value;
    logic [31:0] fp;
  } dot_apb_vec_t;

  function automatic dot_apb_vec_t dot_apb_vector(input int m);
    // {activation, opposite activation, weight, both scales, integer, FP32}
    case (m)
      0: return {8'hf9,8'h07,8'h03,8'h7f,-32'sd21,  32'hc1a8_0000};
      1: return {8'h38,8'hb8,8'h38,8'h7f, 32'sd1024,32'h4480_0000};
      2: return {8'hbc,8'h3c,8'h3c,8'h7f,-32'sd1024,32'hc480_0000};
      3: return {8'h0f,8'h07,8'h07,8'h7f,-32'sd144, 32'hc310_0000};
      4: return {8'h38,8'hb8,8'h0a,8'h7f,-32'sd2048,32'hc500_0000};
      5: return {8'h0a,8'h02,8'h02,8'h38,-32'sd4,   32'hc080_0000};
      // Reserved encodings use the weight byte sign, unlike mode 4.
      6: return {8'h38,8'hb8,8'h0a,8'h7f, 32'sd2048,32'h4500_0000};
      7: return {8'h38,8'hb8,8'h82,8'h7f,-32'sd2048,32'hc500_0000};
      default: return 'x;
    endcase
  endfunction

  // 9507, mode 5. Each E2M1 lane contributes (+/-2) * 2, so the
  // unscaled Q2 sum is +/-512. Scale codes 00..08 represent k/512.
  task automatic check_dot_scale(virtual chip_comm_if v,
      input logic [7:0] sa, sw, input logic negative,
      input logic signed [31:0] expected_acc, input logic [31:0] expected_fp);
    logic [31:0] result;
    logic err;
    @(negedge v.clk);
    v.dot_valid_i = 1;
    v.dot_accum_en = 1;
    v.dot_accum_clear = 1;
    v.dot_act_scale = sa;
    v.dot_wt_scale = sw;
    v.dot_act_stream = negative ? {32{4'hc}} : {32{4'h4}};
    v.dot_wt_stream = {32{4'h4}};
    @(negedge v.clk);
    v.dot_valid_i = 0;
    v.dot_accum_en = 0;
    v.dot_accum_clear = 0;
    v.dot_act_stream = '0;
    v.dot_wt_stream = '0;
    @(posedge v.clk);
    #1;
    if ({v.dot_valid_o,v.dot_fp32_o,v.dot_accum_o} !== {1'b1,expected_fp,expected_acc})
      `uvm_fatal("DOT_SCALE_PIPE", $sformatf("scales=%h/%h valid/fp/acc=%b/%h/%0d expected=1/%h/%0d",
                 sa,sw,v.dot_valid_o,v.dot_fp32_o,v.dot_accum_o,expected_fp,expected_acc))
    // SETUP coincides with capture of the valid output. ACCESS must
    // return that exact snapshot after the live output has become zero.
    apb_read(v, REG_DOT_RESULT, result, err);
    if (err !== 0 || result !== expected_fp || {v.dot_valid_o,v.dot_fp32_o,v.dot_accum_o} !== '0)
      `uvm_fatal("DOT_SCALE_CSR", $sformatf("scales=%h/%h err=%b snapshot=%h expected=%h",
                 sa,sw,err,result,expected_fp))
  endtask

  task automatic run_dot_apb_flow(virtual chip_comm_if v);
    localparam logic [31:0] LPX_RESET = 32'h012d_832a;
    dot_apb_vec_t old_op, new_op, op;
    logic [31:0] cfg, rdata, prev_fp, before_edge, after_edge;
    logic signed [31:0] prev_acc;
    logic err, prev_valid, inverse, payload;
    int cycles, outputs, bubbles, writes, reads, holds;
    bit [7:0] modes;

    init_chip_vif(v);
    apb_read(v, REG_LPX_CFG, rdata, err);
    if (err !== 0 || rdata !== LPX_RESET)
      `uvm_fatal("DOT_CFG_RESET", $sformatf("LPX_CFG=%h",rdata))
    apb_read(v, REG_DOT_RESULT, rdata, err);
    if (err !== 0 || rdata !== 0)
      `uvm_fatal("DOT_RESULT_RESET", $sformatf("DOT_RESULT=%h",rdata))
    prev_valid = 0;
    prev_acc = 0;
    prev_fp = 0;
    old_op = dot_apb_vector(5);

    for (int m = 0; m < 8; m++) begin
      new_op = dot_apb_vector(m);
      cfg = LPX_RESET;
      cfg[18:16] = m[2:0];
      cfg[19] = m[0];
      // Each consecutive pair is a complete APB SETUP/ACCESS transfer.
      //       0     1      2      3      4      5      6      7
      // APB   write cfg    read 098      read 098      read 070
      // input old  -old    new   -new    new    0      0      0
      // valid  1     1      1      0      1     0      0      0
      // acc   old    0     new     0     new   hold   hold   clear
      for (int b = 0; b < 8; b++) begin
        @(negedge v.clk);
        v.psel = 1;
        v.penable = b[0];
        v.pwrite = b < 2;
        v.paddr = (b >= 2 && b < 6) ? REG_DOT_RESULT : REG_LPX_CFG;
        v.pwdata = cfg;
        op = b < 2 ? old_op : new_op;
        inverse = b == 1 || b == 3;
        payload = b <= 4;
        v.dot_valid_i = payload && b != 3;
        v.dot_accum_en = b != 7;
        v.dot_accum_clear = b == 0 || b == 7;
        v.dot_act_scale = op.scale;
        v.dot_wt_scale = op.scale;
        v.dot_act_stream = payload ? {120'd0,(inverse ? op.opposite : op.a)} : '0;
        v.dot_wt_stream = payload ? {120'd0,op.w} : '0;

        // Sample APB at the actual transfer edge, before the CSR NBA.
        // At b=3 the CSR takes -old. At b=5 it ignores the invalid -new.
        before_edge = b == 3 ? old_op.fp : b == 5 ? new_op.fp : cfg;
        after_edge = b == 3 ? old_op.fp ^ 32'h8000_0000 : before_edge;
        @(posedge v.clk);
        if (v.penable) begin
          if ({v.pready,v.pslverr} !== 2'b10)
            `uvm_fatal("DOT_APB_HANDSHAKE", $sformatf("mode=%0d b=%0d",m,b))
          if (v.pwrite) writes++;
          else begin
            if (v.prdata !== before_edge)
              `uvm_fatal("DOT_APB_PRE", $sformatf("mode=%0d b=%0d got=%h expected=%h",m,b,v.prdata,before_edge))
            reads++;
          end
        end
        #1;
        if (v.penable && !v.pwrite && v.prdata !== after_edge)
          `uvm_fatal("DOT_APB_POST", $sformatf("mode=%0d b=%0d got=%h expected=%h",m,b,v.prdata,after_edge))
        if ({v.dot_valid_o,v.dot_fp32_o,v.dot_accum_o} !== {prev_valid,prev_fp,prev_acc})
          `uvm_fatal("DOT_APB_PIPE", $sformatf("mode=%0d b=%0d valid/fp/acc=%b/%h/%0d expected=%b/%h/%0d",
                     m,b,v.dot_valid_o,v.dot_fp32_o,v.dot_accum_o,prev_valid,prev_fp,prev_acc))
        cycles++;
        if (prev_valid) outputs++;
        else bubbles++;
        if (b == 5) holds++;
        prev_valid = v.dot_valid_i;
        prev_fp = payload ? op.fp ^ (inverse ? 32'h8000_0000 : 0) : 0;
        prev_acc = (inverse || b == 7) ? 0 : op.value;
      end
      old_op = new_op;
      modes[m] = 1;
    end

    // Keep valid high across a core-only reset. The always-on configuration
    // and last valid result survive. The two reset synchronizer stages must
    // release before a fresh pair of DOT sampling edges can produce data.
    @(negedge v.clk);
    v.psel = 0;
    v.penable = 0;
    v.dot_valid_i = 1;
    v.dot_accum_en = 1;
    v.dot_accum_clear = 1;
    v.dot_act_stream = 128'h38;
    v.dot_wt_stream = 128'h82;
    @(posedge v.clk);
    #1;
    if ({v.dot_valid_o,v.dot_fp32_o,v.dot_accum_o} !== '0)
      `uvm_fatal("DOT_APB_DRAIN", "last bubble did not clear the accumulator")
    apb_write(v, REG_CTRL, 32'h1e, err);
    if (err !== 0 || {v.dot_valid_o,v.dot_fp32_o,v.dot_accum_o} !== '0)
      `uvm_fatal("DOT_SOFT_RESET", "live DOT result not reset")
    apb_read(v, REG_LPX_CFG, rdata, err);
    if (err !== 0 || rdata !== cfg) `uvm_fatal("DOT_SOFT_CFG", "configuration lost")
    apb_read(v, REG_DOT_RESULT, rdata, err);
    if (err !== 0 || rdata !== new_op.fp) `uvm_fatal("DOT_SOFT_CSR", "snapshot lost")
    apb_write(v, REG_CTRL, 32'h1c, err);
    if (err !== 0) `uvm_fatal("DOT_SOFT_RELEASE", "CTRL write failed")
    for (int i = 1; i <= 4; i++) begin
      @(posedge v.clk);
      #1;
      if ({v.dot_valid_o,v.dot_fp32_o,v.dot_accum_o} !==
          (i == 4 ? {1'b1,new_op.fp,new_op.value} : 65'd0))
        `uvm_fatal("DOT_RESET_LATENCY", $sformatf("bad output after release at edge %0d",i))
    end
    // Hard reset with a valid result and another operation in flight.
    @(negedge v.clk);
    init_chip_vif(v);
    if ({v.dot_valid_o,v.dot_fp32_o,v.dot_accum_o} !== '0)
      `uvm_fatal("DOT_RAW_RESET", "DOT outputs survived hard reset")
    apb_read(v, REG_LPX_CFG, rdata, err);
    if (err !== 0 || rdata !== LPX_RESET) `uvm_fatal("DOT_RAW_CFG", "bad reset LPX_CFG")
    apb_read(v, REG_DOT_RESULT, rdata, err);
    if (err !== 0 || rdata !== 0) `uvm_fatal("DOT_RAW_CSR", "bad reset DOT_RESULT")
    if (modes != '1 || cycles != 64 || outputs != 32 || bubbles != 32 ||
        writes != 8 || reads != 24 || holds != 8)
      `uvm_fatal("DOT_APB_COVERAGE", "incomplete APB/DOT schedule")
    // The reset LPX_CFG selects mode 5 with zero skipping enabled.
    // Test each scale port independently, then the pair. With 04/04,
    // 512 * (4/512)^2 = 1/32. Only the integer path caps its right
    // shift at 7 bits, so the intermediate 128 becomes integer 1.
    check_dot_scale(v, 8'h01, 8'h38, 1'b0,  32'sd1, 32'h3f80_0000);
    check_dot_scale(v, 8'h38, 8'h07, 1'b1, -32'sd7, 32'hc0e0_0000);
    check_dot_scale(v, 8'h04, 8'h04, 1'b0,  32'sd1, 32'h3d00_0000);
    check_dot_scale(v, 8'h08, 8'h38, 1'b0,  32'sd8, 32'h4100_0000);
    check_dot_scale(v, 8'h00, 8'h38, 1'b0,  32'sd0, 32'h0000_0000);
    $display("DOT_APB_SCALE_PASS mode=5 subnormal=3 min_normal=1 zero=1 csr_reads=5");
    $display("DOT_APB_PASS modes=8 cycles=%0d valid=%0d bubbles=%0d cfg_writes=%0d sweep_reads=%0d csr_holds=%0d soft_reset=1 hard_reset=1",cycles,outputs,bubbles,writes,reads,holds);
  endtask

  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    if (mode == "full") begin
      run_chip_commercial_flow(vif1, 1);
    end else if (mode == "superlane2") begin
      run_chip_commercial_flow(vif2, 2);
    end else if (mode == "superlane4") begin
      run_chip_commercial_flow(vif4, 4);
    end else if (mode == "pipe_lockstep") begin
      run_pipe_lockstep_flow();
    end else if (mode == "lpx_soc_integrated") begin
      run_lpx_soc_integrated_flow(vif1);
    end else if (mode == "dot_apb") begin
      run_dot_apb_flow(vif1);
    end else if (mode == "async_axis_cdc") begin
      run_async_axis_cdc_flow(vif_cdc);
    end else begin
      `uvm_fatal("BAD_MODE", $sformatf("Unknown MODE=%s", mode))
    end
    `uvm_info("NEW_UVM_PASS", $sformatf("chip_commercial mode=%s PASSED", mode), UVM_LOW)
    phase.drop_objection(this);
  endtask
endclass

module chip_commercial_tb;
  logic clk = 1'b0;
  always #1.5 clk = ~clk;       // 333.3 MHz LPU Core Clock

  logic host_clk = 1'b0;
  always #3.5 host_clk = ~host_clk; // 142.9 MHz Asynchronous PCIe/C2C Host Clock

  chip_comm_if     if1(clk, clk);
  chip_comm_if     if2(clk, clk);
  chip_comm_if     if4(clk, clk);
  chip_comm_if     if_cdc(clk, host_clk);
  pipe_lockstep_if pif(clk);

  `define BIND_CHIP_TOP(INST, SL_NUM, CDC_EN, IF) \
  groq_lpu_chip_top #( \
    .P_NUM_SUPERLANES     (SL_NUM), \
    .P_MEM_BANKS          (4), \
    .P_MEM_BANK_ID_W      (2), \
    .P_MEM_ADDR_W         (3), \
    .P_IMEM_DEPTH         (8), \
    .P_VXM_PIPE_STAGE     (1'b1), \
    .P_ENABLE_LPX_ENGINES (1'b1), \
    .P_ENABLE_AXIS_CDC    (CDC_EN) \
  ) INST ( \
    .clk                     (IF.clk), \
    .rst_n                   (IF.rst_n), \
    .scan_mode_i             (IF.scan_mode), \
    .csr_psel_i              (IF.psel), \
    .csr_penable_i           (IF.penable), \
    .csr_pwrite_i            (IF.pwrite), \
    .csr_paddr_i             (IF.paddr), \
    .csr_pwdata_i            (IF.pwdata), \
    .csr_prdata_o            (IF.prdata), \
    .csr_pready_o            (IF.pready), \
    .csr_pslverr_o           (IF.pslverr), \
    .irq_o                   (IF.irq), \
    .dma_desc_push_valid_i   (IF.dma_desc_valid), \
    .dma_desc_push_data_i    (IF.dma_desc_data), \
    .dma_desc_push_ready_o   (IF.dma_desc_ready), \
    .dma_payload_valid_i     (IF.dma_pay_valid), \
    .dma_payload_data_i      (IF.dma_pay_data), \
    .dma_payload_parity_i    (IF.dma_pay_parity), \
    .dma_payload_ready_o     (IF.dma_pay_ready), \
    .dma_superlane_mask_i    (IF.dma_sl_mask), \
    .s_axis_aclk             (IF.host_clk), \
    .s_axis_aresetn          (IF.host_rst_n), \
    .s_axis_tvalid           (IF.s_axis_tvalid), \
    .s_axis_tready           (IF.s_axis_tready), \
    .s_axis_tdata            (IF.s_axis_tdata), \
    .s_axis_tkeep            (IF.s_axis_tkeep), \
    .s_axis_tlast            (IF.s_axis_tlast), \
    .s_axis_tuser            (IF.s_axis_tuser), \
    .kv_in_ready_o           (IF.kv_in_ready), \
    .kv_pending_o            (IF.kv_pending), \
    .kv_in_valid_i           (IF.kv_in_valid), \
    .kv_in_lo_i              (IF.kv_in_lo), \
    .kv_in_hi_i              (IF.kv_in_hi), \
    .kv_in_bank_i            (IF.kv_in_bank), \
    .kv_in_addr_i            (IF.kv_in_addr), \
    .kv_out_valid_o          (IF.kv_out_valid), \
    .kv_out_vec_o            (IF.kv_out_vec), \
    .kv_out_scale_o          (IF.kv_out_scale), \
    .kv_out_autoprom_o       (IF.kv_out_autoprom), \
    .dot_valid_i             (IF.dot_valid_i), \
    .dot_accum_en_i          (IF.dot_accum_en), \
    .dot_accum_clear_i       (IF.dot_accum_clear), \
    .dot_act_scale_i         (IF.dot_act_scale), \
    .dot_wt_scale_i          (IF.dot_wt_scale), \
    .dot_act_stream_i        (IF.dot_act_stream), \
    .dot_wt_stream_i         (IF.dot_wt_stream), \
    .dot_valid_o             (IF.dot_valid_o), \
    .dot_fp32_o              (IF.dot_fp32_o), \
    .dot_accum_o             (IF.dot_accum_o), \
    .spec_valid_i            (IF.spec_valid_i), \
    .spec_logits_i           (IF.spec_logits), \
    .spec_token_ids_i        (IF.spec_token_ids), \
    .spec_rng_seed_step_i    (IF.spec_rng_seed_step), \
    .spec_tree_parent_i      (IF.spec_tree_parent), \
    .spec_tree_draft_prob_i  (IF.spec_tree_draft_prob), \
    .spec_tree_target_prob_i (IF.spec_tree_target_prob), \
    .spec_tree_rand_u_i      (IF.spec_tree_rand_u), \
    .spec_tree_draft_tok_i   (IF.spec_tree_draft_tok), \
    .spec_bonus_tok_i        (IF.spec_bonus_tok), \
    .spec_valid_o            (IF.spec_valid_o), \
    .spec_selected_tok_o     (IF.spec_selected_tok), \
    .spec_total_emitted_o    (IF.spec_total_emitted), \
    .spec_committed_toks_o   (IF.spec_committed_toks), \
    .spec_kv_advance_o       (IF.spec_kv_advance), \
    .c2c_rx_ts1_seen_i       (IF.rx_ts1), \
    .c2c_rx_ts2_seen_i       (IF.rx_ts2), \
    .c2c_deskew_done_i       (IF.deskew_done), \
    .c2c_retrain_req_i       (IF.retrain_req), \
    .c2c_nack_req_i          (IF.nack_req_in), \
    .c2c_nack_seq_i          (IF.nack_seq_in), \
    .c2c_rx_tx_timestamp_i   (IF.rx_ts), \
    .c2c_rx_crc8_i           (IF.rx_crc8), \
    .phy_rx_valid_i          (IF.phy_rx_valid), \
    .phy_rx_frame_i          (IF.phy_rx_frame), \
    .phy_tx_valid_o          (IF.phy_tx_valid), \
    .phy_tx_frame_o          (IF.phy_tx_frame), \
    .c2c_link_up_o           (IF.link_up), \
    .c2c_replay_active_o     (IF.replay_active), \
    .c2c_nack_req_o          (IF.nack_req_out), \
    .c2c_nack_seq_o          (IF.nack_seq_out), \
    .obs_east_valid_o        (IF.obs_east_v), \
    .obs_east_data_o         (IF.obs_east_d), \
    .obs_west_valid_o        (IF.obs_west_v), \
    .obs_west_data_o         (IF.obs_west_d), \
    .slice_halted_o          (IF.slice_halted), \
    .fault_flags_o           (IF.fault_flags), \
    .droop_bleed_mask_o      (IF.droop_bleed), \
    .emerg_throttle_o        (IF.emerg_throttle) \
  );

  // Use the issued (already masked) SID and fabric payload, including held
  // data on invalid streams. This reference does not use the MXM zero mask.
  function automatic logic [4:0] count_zero_bytes(
    input logic [4:0] sid, input logic [15:0][127:0] east, west
  );
    logic [127:0] data;
    data = sid[4] ? west[sid[3:0]] : east[sid[3:0]];
    count_zero_bytes = '0;
    for (int i = 0; i < 16; i++)
      count_zero_bytes += (data[8*i +: 8] == 8'd0);
  endfunction

  // Sample APB at the transfer edge before NBA updates. The PMU counts
  // RUN cycles even when dispatch is blocked and holds on 32-bit overflow.
  `define ZERO_REF(INST,S) count_zero_bytes(INST.gen_superlane[0].vliw_bndl_sl[S][111:107], \
    INST.gen_superlane[0].ed_sl[S], INST.gen_superlane[0].wd_sl[S])
  `define CHECK_ZERO(INST,IF) \
    always @(posedge clk) begin : check_zero_``INST \
      logic [31:0] total; \
      logic [32:0] next_total; \
      logic [4:0] zw, ze; \
      logic [7:0] skips; \
      if (IF.rst_n !== 1'b1 || INST.aon_rst_n !== 1'b1) total <= '0; \
      else begin \
        zw = `ZERO_REF(INST,SLICE_MXM_W); \
        ze = `ZERO_REF(INST,SLICE_MXM_E); \
        skips = {3'd0,zw} + {3'd0,ze}; \
        if ($isunknown(skips) || {INST.sl_zero_skip_w[0],INST.sl_zero_skip_e[0]} !== {zw,ze}) \
          $fatal(1,"%m zero counts W/E expected %0d/%0d got %0d/%0d",zw,ze,INST.sl_zero_skip_w[0],INST.sl_zero_skip_e[0]); \
        if (INST.u_csr.pmu_zero_skip_tot_q !== total) \
          $fatal(1,"%m PMU expected %0d got %0d",total,INST.u_csr.pmu_zero_skip_tot_q); \
        if (IF.psel && IF.penable && !IF.pwrite && IF.paddr inside {12'h060,12'h07C}) begin \
          if ({IF.pready, IF.pslverr} !== 2'b10 || IF.prdata !== \
              (IF.paddr == 12'h060 ? {skips,INST.sl0_vxm_reduce_max,INST.sl0_vxm_reduce_sum} : total)) \
            $fatal(1,"%m APB %03h got %08h expected skips=%0d total=%0d",IF.paddr,IF.prdata,skips,total); \
        end \
        next_total = {1'b0,total} + {25'd0,skips}; \
        if (INST.csr_soft_rst) total <= '0; \
        else if (INST.csr_icu_enable && !(&IF.slice_halted) && !next_total[32]) total <= next_total[31:0]; \
      end \
    end
  `CHECK_ZERO(u_dut_sl1, if1)
  `CHECK_ZERO(u_dut_sl2, if2)
  `CHECK_ZERO(u_dut_sl4, if4)
  `CHECK_ZERO(u_dut_axis_cdc, if_cdc)
  `undef CHECK_ZERO
  `undef ZERO_REF

  // Check dispatch on every falling edge, after the APB and ICU NBA updates.
  `define CHECK_ISSUE(INST, IF) \
    assign IF.mbist_blocks_issue = INST.csr_icu_enable && INST.csr_mbist_en && \
      !INST.effective_icu_en && !(|INST.sl_vliw_valid) && !(|INST.sl0_pc_slice); \
    always @(negedge clk) begin \
      if (IF.rst_n && INST.csr_icu_enable && INST.csr_mbist_en && \
          IF.mbist_blocks_issue !== 1'b1) $fatal(1, "%m MBIST leaked an instruction"); \
      if (IF.rst_n && INST.core_rst_n && INST.effective_icu_en !== \
          (INST.csr_icu_enable && !INST.csr_mbist_en && \
           (INST.csr_dma_overlap_en || !INST.dma_busy))) $fatal(1, "%m dispatch mismatch"); \
    end
  `CHECK_ISSUE(u_dut_sl1, if1)
  `CHECK_ISSUE(u_dut_sl2, if2)
  `CHECK_ISSUE(u_dut_sl4, if4)
  `CHECK_ISSUE(u_dut_axis_cdc, if_cdc)
  `undef CHECK_ISSUE

  `BIND_CHIP_TOP(u_dut_sl1,      1, 1'b0, if1)
  `BIND_CHIP_TOP(u_dut_sl2,      2, 1'b0, if2)
  `BIND_CHIP_TOP(u_dut_sl4,      4, 1'b0, if4)
  for (genvar sl = 0; sl < 4; sl++) begin : gen_lane_monitor
    // Match the top-level observation register on SL0.
    always @(posedge clk) begin
      if4.lane_east_v[sl] <= u_dut_sl4.gen_superlane[sl].ev_sl[2][0];
      if4.lane_east_d[sl] <= u_dut_sl4.gen_superlane[sl].ed_sl[2][0];
    end
  end
  `BIND_CHIP_TOP(u_dut_axis_cdc, 1, 1'b1, if_cdc)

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
    uvm_config_db#(virtual chip_comm_if)::set(null, "*", "vif4", if4);
    uvm_config_db#(virtual chip_comm_if)::set(null, "*", "vif_cdc", if_cdc);
    uvm_config_db#(virtual pipe_lockstep_if)::set(null, "*", "pif", pif);
    run_test();
  end
endmodule
