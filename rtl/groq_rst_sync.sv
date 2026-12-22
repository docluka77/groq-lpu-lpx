// =============================================================================
// File: rtl/groq_rst_sync.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Commercial Tapeout-Grade 2-FF Async-Assert / Sync-Deassert
//              Reset Synchronizer with DFT Scan Bypass (scan_mode_i).
//              Eliminates Reset Domain Crossing (RDC) glitches and provides a
//              dedicated clean FF root for large-fanout reset buffer trees.
// =============================================================================
`ifndef GROQ_RST_SYNC_SV
`define GROQ_RST_SYNC_SV

module groq_rst_sync #(
  parameter int unsigned P_STAGES = 2
) (
  input  logic clk,
  input  logic raw_rst_n_i,
  input  logic soft_rst_i,
  input  logic scan_mode_i,
  output logic rst_sync_n_o
);

  localparam int unsigned STG = (P_STAGES < 2) ? 2 : P_STAGES;

  wire async_rst_n = scan_mode_i ? raw_rst_n_i : (raw_rst_n_i & ~soft_rst_i);

  // Only the final stage drives asynchronous reset pins downstream.
  logic [STG-2:0] sync_ff_q;
  logic           sync_out_q;

  always_ff @(posedge clk or negedge async_rst_n) begin
    if (!async_rst_n) begin
      {sync_out_q, sync_ff_q} <= '0;
    end else begin
      {sync_out_q, sync_ff_q} <= {sync_ff_q, 1'b1};
    end
  end

  assign rst_sync_n_o = scan_mode_i ? raw_rst_n_i : sync_out_q;

`ifdef FORMAL
  logic f_past_valid;
  logic f_prev_unscan_rst;
  initial begin
    f_past_valid      = 1'b0;
    f_prev_unscan_rst = 1'b0;
  end
  always @(posedge clk) begin
    f_past_valid      <= 1'b1;
    f_prev_unscan_rst <= !scan_mode_i && (!raw_rst_n_i || soft_rst_i);
  end

  always_comb begin
    // 1. DFT scan mode always provides direct ATPG control of reset output
    if (scan_mode_i) begin
      assert (rst_sync_n_o == raw_rst_n_i);
    end
    // 2. Async assertion immediately drives synchronized reset low
    if (!scan_mode_i && (!raw_rst_n_i || soft_rst_i)) begin
      assert (rst_sync_n_o == 1'b0);
    end
  end

  always @(posedge clk) begin
    if (f_past_valid && !scan_mode_i && f_prev_unscan_rst) begin
      // At least 1 full cycle low after async reset release (2-FF deassert)
      assert (rst_sync_n_o == 1'b0);
    end
  end
`endif

endmodule : groq_rst_sync

`endif // GROQ_RST_SYNC_SV
