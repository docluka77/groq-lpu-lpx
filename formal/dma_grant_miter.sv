// Combinational two-state equivalence for the default 4-entry DMA.
// The extractor cuts the sole always_ff on both sides. All 598 state bits
// are common free inputs, even for unreachable ring counts or stale tags.
module dma_grant_miter (
    input logic clk, rst_n, active_i,
    input logic [1:0] target_i,
    input logic [594:0] other_i,
    input logic [15:0] global_cycle_i,
    input logic vliw_active_window_i, vliw_sram_busy_i,
    input logic vliw_sram_w_busy_i, vliw_sram_e_busy_i,
    input logic desc_push_valid_i,
    input logic [127:0] desc_push_data_i,
    input logic dma_payload_valid_i,
    input logic [127:0] dma_payload_data_i,
    input logic [15:0] dma_payload_parity_i,
    output logic [7:0] gold_ctrl, dut_ctrl,
    output logic bad_match, bad_contract
);
  logic [7:0] ctrl [0:1];
  // Push/pop (2), ring (10), IMEM (163), SRAM (2*146), counters/IRQ (25).
  logic [491:0] rest [0:1];
  for (genvar i = 0; i < 2; i++) begin : g_dma
    logic [2:0] decisions_o;
    logic desc_push_ready_o, full_o, empty_o;
    logic [1:0] head_ptr_o, tail_ptr_o;
    logic [2:0] desc_count_o;
    logic dma_payload_ready_o, imem_wr_en_o;
    logic [2:0] imem_wr_slice_o;
    logic [15:0] imem_wr_addr_o;
    logic [143:0] imem_wr_data_o;
    logic host_mem_w_wr_en_o, host_mem_e_wr_en_o;
    logic [1:0] host_mem_w_bank_o, host_mem_e_bank_o;
    logic [15:0] host_mem_w_addr_o, host_mem_e_addr_o;
    logic [127:0] host_mem_w_data_o, host_mem_e_data_o;
    logic dma_busy_o, dma_window_stall_o, payload_parity_err_o, dma_done_irq_o;
    logic [7:0] completed_desc_cnt_o;
    logic [15:0] beats_transferred_o;

    if (i == 0) begin : g_gold
      dma_grant_gold impl (.*);
    end else begin : g_dut
      dma_grant_dut impl (.*);
    end
    assign ctrl[i] = {dma_busy_o, dma_window_stall_o, payload_parity_err_o,
                      dma_payload_ready_o, decisions_o[0], imem_wr_en_o,
                      host_mem_e_wr_en_o, host_mem_w_wr_en_o};
    assign rest[i] = {decisions_o[2:1], desc_push_ready_o, full_o, empty_o,
                      head_ptr_o, tail_ptr_o, desc_count_o, imem_wr_slice_o,
                      imem_wr_addr_o, imem_wr_data_o, host_mem_w_bank_o,
                      host_mem_w_addr_o, host_mem_w_data_o, host_mem_e_bank_o,
                      host_mem_e_addr_o, host_mem_e_data_o, dma_done_irq_o,
                      completed_desc_cnt_o, beats_transferred_o};
  end
  assign gold_ctrl = ctrl[0];
  assign dut_ctrl = ctrl[1];
  assign bad_match = (gold_ctrl != dut_ctrl) || (rest[0] != rest[1]);

  // Independent contract. Each bit of a nonzero target selects a hemisphere.
  // Any busy destination stalls the entire beat. Parity inhibits writes,
  // including IMEM, without lowering ready or reporting a window stall.
  logic [15:0] parity_bad;
  for (genvar b = 0; b < 16; b++) begin : g_parity
    assign parity_bad[b] = ^{dma_payload_parity_i[b], dma_payload_data_i[8*b +: 8]};
  end
  logic blocked, error, ready, fire;
  assign blocked = (target_i != 0 && (vliw_active_window_i || vliw_sram_busy_i))
                   || |(target_i & {vliw_sram_e_busy_i, vliw_sram_w_busy_i});
  assign error = dma_payload_valid_i && (|parity_bad);
  assign ready = active_i && !blocked;
  assign fire = ready && dma_payload_valid_i && !error;
  assign bad_contract = dut_ctrl != {active_i, active_i && dma_payload_valid_i && blocked,
                                     error, ready, fire, fire && target_i == 0,
                                     {2{fire}} & target_i};
endmodule
