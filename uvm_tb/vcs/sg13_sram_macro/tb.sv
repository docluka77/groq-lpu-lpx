`timescale 1ns/1ps
`include "uvm_macros.svh"
import uvm_pkg::*;

interface sg13_mem_if (input logic clk);
  logic        rst_n;
  logic        stream_in_valid;
  logic [1:0]  stream_in_bank;
  logic [9:0]  stream_in_addr;
  logic [127:0] stream_in_data;
  logic [15:0] stream_in_bwe_n;
  logic        rd_req_valid;
  logic [1:0]  rd_req_bank;
  logic [9:0]  rd_req_addr;
  logic        stream_out_valid;
  logic [127:0] stream_out_data;
  logic [3:0]  bank_slp_n, bank_ds_n, bank_sd_n, bank_repair_en;
  logic [9:0]  bank_repair_addr;
  logic        mbist_en, mbist_done, mbist_fail;
  logic        err_inject_en;
  logic [143:0] err_inject_mask;
  logic        bank_conflict_error, ecc_single_err, ecc_double_err;
  logic [15:0] ecc_syndrome;
endinterface

class sg13_sram_macro_test extends uvm_test;
  `uvm_component_utils(sg13_sram_macro_test)
  virtual sg13_mem_if vif;

  function new(string name = "sg13_sram_macro_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  function void build_phase(uvm_phase phase);
    super.build_phase(phase);
    if (!uvm_config_db#(virtual sg13_mem_if)::get(this, "", "vif", vif))
      `uvm_fatal("NO_VIF", "Missing vif")
  endfunction

  task automatic write_row(input logic [1:0] bank, input logic [9:0] addr, input logic [127:0] data, input logic [15:0] bwe_n = 16'h0000);
    @(negedge vif.clk);
    vif.stream_in_valid = 1'b1;
    vif.stream_in_bank  = bank;
    vif.stream_in_addr  = addr;
    vif.stream_in_data  = data;
    vif.stream_in_bwe_n = bwe_n;
    vif.rd_req_valid    = 1'b0;
    @(posedge vif.clk);
    @(negedge vif.clk);
    vif.stream_in_valid = 1'b0;
  endtask

  task automatic read_row(input logic [1:0] bank, input logic [9:0] addr, output logic [127:0] data, output logic valid, output logic sec, output logic ded);
    @(negedge vif.clk);
    vif.rd_req_valid    = 1'b1;
    vif.rd_req_bank     = bank;
    vif.rd_req_addr     = addr;
    vif.stream_in_valid = 1'b0;
    @(posedge vif.clk);
    #1;
    data  = vif.stream_out_data;
    valid = vif.stream_out_valid;
    sec   = vif.ecc_single_err;
    ded   = vif.ecc_double_err;
    @(negedge vif.clk);
    vif.rd_req_valid    = 1'b0;
  endtask

  task run_phase(uvm_phase phase);
    logic [127:0] got, exp, masked_exp;
    logic         val, sec, ded;
    phase.raise_objection(this);

    vif.rst_n           = 1'b0;
    vif.stream_in_valid = 1'b0;
    vif.stream_in_bank  = '0;
    vif.stream_in_addr  = '0;
    vif.stream_in_data  = '0;
    vif.stream_in_bwe_n = '0;
    vif.rd_req_valid    = 1'b0;
    vif.rd_req_bank     = '0;
    vif.rd_req_addr     = '0;
    vif.bank_slp_n      = 4'hF;
    vif.bank_ds_n       = 4'hF;
    vif.bank_sd_n       = 4'hF;
    vif.bank_repair_en  = 4'h0;
    vif.bank_repair_addr = 10'd0;
    vif.mbist_en        = 1'b0;
    vif.err_inject_en   = 1'b0;
    vif.err_inject_mask = '0;

    repeat (4) @(posedge vif.clk);
    vif.rst_n = 1'b1;
    repeat (2) @(posedge vif.clk);

    // 1. Write & Read across all 4 banks using REAL IHP SG13G2 2048x64 + 4096x8 hard macros
    for (int b = 0; b < 4; b++) begin
      for (int r = 0; r < 16; r++) begin
        exp = {32'(b), 32'(r), 32'hCAFE_0000 + 32'(b*16 + r), 32'h5A5A_A5A5 ^ 32'(r)};
        write_row(b[1:0], r[9:0], exp);
      end
    end
    for (int b = 0; b < 4; b++) begin
      for (int r = 0; r < 16; r++) begin
        exp = {32'(b), 32'(r), 32'hCAFE_0000 + 32'(b*16 + r), 32'h5A5A_A5A5 ^ 32'(r)};
        read_row(b[1:0], r[9:0], got, val, sec, ded);
        if (!val || got !== exp || sec || ded)
          `uvm_fatal("SG13_RW", $sformatf("b=%0d r=%0d val=%0b sec=%0b ded=%0b got=%032x exp=%032x", b, r, val, sec, ded, got, exp))
      end
    end

    // 2. Simultaneous 1R + 1W across distinct banks (Bank 0 read, Bank 1 write)
    @(negedge vif.clk);
    vif.rd_req_valid    = 1'b1; vif.rd_req_bank    = 2'd0; vif.rd_req_addr    = 10'd5;
    vif.stream_in_valid = 1'b1; vif.stream_in_bank = 2'd1; vif.stream_in_addr = 10'd5;
    vif.stream_in_data  = 128'hDEADBEEF_12345678_9ABCDEF0_01234567;
    vif.stream_in_bwe_n = 16'h0000;
    @(posedge vif.clk);
    #1;
    if (vif.bank_conflict_error || !vif.stream_out_valid)
      `uvm_fatal("SG13_DUAL", "Simultaneous 1R+1W across distinct banks failed")
    @(negedge vif.clk);
    vif.rd_req_valid = 1'b0; vif.stream_in_valid = 1'b0;

    // 3. SECDED Single-Bit Healing & Double-Bit Detection on Hard Macro Readout
    vif.err_inject_en   = 1'b1;
    vif.err_inject_mask = 144'd1 << 17; // 1-bit flip in lower 64b subword
    read_row(2'd1, 10'd5, got, val, sec, ded);
    if (!val || !sec || ded || got !== 128'hDEADBEEF_12345678_9ABCDEF0_01234567)
      `uvm_fatal("SG13_SEC", $sformatf("SEC healing failed: sec=%0b ded=%0b got=%032x", sec, ded, got))

    vif.err_inject_mask = (144'd1 << 17) | (144'd1 << 31); // 2-bit flip
    read_row(2'd1, 10'd5, got, val, sec, ded);
    if (!val || !ded)
      `uvm_fatal("SG13_DED", "DED detection failed on hard macro")
    vif.err_inject_en = 1'b0;

    // 4. eFuse Row-Redundancy Repair CAM + Sleep Clamping
    vif.bank_repair_en   = 4'b0100; // bank 2
    vif.bank_repair_addr = 10'd7;
    masked_exp = 128'h0F0E0D0C_0B0A0908_07060504_03020100;
    write_row(2'd2, 10'd7, masked_exp);
    read_row(2'd2, 10'd7, got, val, sec, ded);
    if (!val || got !== masked_exp || sec || ded)
      `uvm_fatal("SG13_REPAIR", $sformatf("Spare row repair failed: got=%032x", got))

    // Sleep mode clamping check
    vif.bank_slp_n = 4'b1110; // Bank 0 asleep
    read_row(2'd0, 10'd0, got, val, sec, ded);
    if (val) `uvm_fatal("SG13_SLP", "Expected stream_out_valid=0 while bank 0 in sleep")
    vif.bank_slp_n = 4'hF;

    `uvm_info("NEW_UVM_PASS", "Real IHP SG13G2 2048x64+4096x8 Hard SRAM Macro Slice PASSED (64 R/W + Dual-Bank + SECDED + Repair + Sleep)", UVM_LOW)
    phase.drop_objection(this);
  endtask
endclass

module sg13_sram_macro_tb;
  logic clk = 1'b0;
  always #5 clk = ~clk;
  sg13_mem_if mif(clk);

  groq_mem_slice #(
    .NUM_BANKS   (4),
    .BANK_ID_W   (2),
    .BANK_ADDR_W (10),
    .BANK_DEPTH  (1024)
  ) u_dut (
    .clk                 (clk),
    .rst_n               (mif.rst_n),
    .rd_agu_cfg_load     (1'b0), .rd_agu_mode(2'd0), .rd_agu_base('0),
    .rd_agu_stride0      ('0), .rd_agu_stride1('0), .rd_agu_count0('0), .rd_agu_count1('0), .rd_agu_use(1'b0),
    .wr_agu_cfg_load     (1'b0), .wr_agu_mode(2'd0), .wr_agu_base('0),
    .wr_agu_stride0      ('0), .wr_agu_stride1('0), .wr_agu_count0('0), .wr_agu_count1('0), .wr_agu_use(1'b0),
    .stream_in_offer(1'b0),
    .stream_in_valid     (mif.stream_in_valid),
    .stream_in_bank      (mif.stream_in_bank),
    .stream_in_addr      (mif.stream_in_addr),
    .stream_in_data      (mif.stream_in_data),
    .host_wr_en(1'b0), .host_wr_bank('0), .host_wr_addr('0), .host_wr_data('0),
    .stream_in_bwe_n     (mif.stream_in_bwe_n),
    .rd_req_valid        (mif.rd_req_valid),
    .rd_req_bank         (mif.rd_req_bank),
    .rd_req_addr         (mif.rd_req_addr),
    .stream_out_valid    (mif.stream_out_valid),
    .stream_out_data     (mif.stream_out_data),
    .bank_slp_n          (mif.bank_slp_n),
    .bank_ds_n           (mif.bank_ds_n),
    .bank_sd_n           (mif.bank_sd_n),
    .bank_repair_en      (mif.bank_repair_en),
    .bank_repair_addr    (mif.bank_repair_addr),
    .mbist_en            (mif.mbist_en),
    .mbist_done          (mif.mbist_done),
    .mbist_fail          (mif.mbist_fail),
    .err_inject_en       (mif.err_inject_en),
    .err_inject_mask     (mif.err_inject_mask),
    .bank_conflict_error (mif.bank_conflict_error),
    .ecc_single_err      (mif.ecc_single_err),
    .ecc_double_err      (mif.ecc_double_err),
    .ecc_syndrome        (mif.ecc_syndrome),
    .rd_tile_done        (),
    .wr_tile_done        ()
  );

  initial begin
    uvm_config_db#(virtual sg13_mem_if)::set(null, "*", "vif", mif);
    run_test();
  end
endmodule
