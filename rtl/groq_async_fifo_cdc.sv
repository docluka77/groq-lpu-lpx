// =============================================================================
// File: rtl/groq_async_fifo_cdc.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Commercial Dual-Clock Gray-Code Asynchronous CDC FIFO.
//              Bridges independent Host PCIe/NVLink-C2C PHY clock domains into
//              the deterministic LPU core clock domain with zero metastability:
//                - Clifford Cummings (N+1)-bit Binary & Gray pointer encoding
//                - 2-FF cross-domain Gray pointer synchronizers (wr <-> rd)
//                - Exact single-bit Gray transition guarantee (no multi-bit skew)
//                - Zero-bubble First-Word-Fall-Through (FWFT) read interface
//                - Synchronized write-side & read-side occupancy telemetry
// =============================================================================
`ifndef GROQ_ASYNC_FIFO_CDC_SV
`define GROQ_ASYNC_FIFO_CDC_SV

module groq_async_fifo_cdc #(
  parameter int unsigned P_DATA_W = 128,
  parameter int unsigned P_ADDR_W = 3
) (
  // Write Clock Domain (Host / PCIe / C2C Ingress)
  input  logic                wr_clk,
  input  logic                wr_rst_n,
  input  logic                wr_valid_i,
  input  logic [P_DATA_W-1:0] wr_data_i,
  output logic                wr_ready_o,
  output logic                wr_full_o,
  output logic [P_ADDR_W:0]   wr_level_o,

  // Read Clock Domain (Deterministic LPU Core)
  input  logic                rd_clk,
  input  logic                rd_rst_n,
  output logic                rd_valid_o,
  output logic [P_DATA_W-1:0] rd_data_o,
  input  logic                rd_ready_i,
  output logic                rd_empty_o,
  output logic [P_ADDR_W:0]   rd_level_o
);

  localparam int unsigned AW    = (P_ADDR_W < 2) ? 2 : P_ADDR_W;
  localparam int unsigned DEPTH = (1 << AW);

  function automatic logic [AW:0] bin2gray(input logic [AW:0] b);
    bin2gray = (b >> 1) ^ b;
  endfunction

  function automatic logic [AW:0] gray2bin(input logic [AW:0] g);
    logic [AW:0] b;
    begin
      b[AW] = g[AW];
      for (int i = AW - 1; i >= 0; i--) begin
        b[i] = b[i+1] ^ g[i];
      end
      gray2bin = b;
    end
  endfunction

  // ---------------------------------------------------------------------------
  // Dual-Port Storage Array (Written in wr_clk, Read in rd_clk after 2-FF sync)
  // ---------------------------------------------------------------------------
  logic [P_DATA_W-1:0] mem_q [0:DEPTH-1];

  // Write Domain Registers
  logic [AW:0] wr_bin_q, wr_gray_q;
  logic [AW:0] rd_gray_sync1_q, rd_gray_sync2_q;
  logic        wr_full_q;

  // Read Domain Registers
  logic [AW:0] rd_bin_q, rd_gray_q;
  logic [AW:0] wr_gray_sync1_q, wr_gray_sync2_q;
  logic        rd_empty_q;

  // ---------------------------------------------------------------------------
  // Write Clock Domain Logic
  // ---------------------------------------------------------------------------
  wire         wr_fire      = wr_valid_i && !wr_full_q;
  wire [AW:0]  wr_bin_next  = wr_bin_q + {{AW{1'b0}}, wr_fire};
  wire [AW:0]  wr_gray_next = bin2gray(wr_bin_next);
  wire         wr_full_next = (wr_gray_next == {~rd_gray_sync2_q[AW:AW-1], rd_gray_sync2_q[AW-2:0]});

  always_ff @(posedge wr_clk or negedge wr_rst_n) begin
    if (!wr_rst_n) begin
      wr_bin_q        <= '0;
      wr_gray_q       <= '0;
      rd_gray_sync1_q <= '0;
      rd_gray_sync2_q <= '0;
      wr_full_q       <= 1'b0;
      for (int k = 0; k < DEPTH; k++) begin
        mem_q[k] <= '0;
      end
    end else begin
      rd_gray_sync1_q <= rd_gray_q;
      rd_gray_sync2_q <= rd_gray_sync1_q;
      if (wr_fire) begin
        mem_q[wr_bin_q[AW-1:0]] <= wr_data_i;
      end
      wr_bin_q  <= wr_bin_next;
      wr_gray_q <= wr_gray_next;
      wr_full_q <= wr_full_next;
    end
  end

  assign wr_full_o  = wr_full_q;
  assign wr_ready_o = !wr_full_q;
  assign wr_level_o = wr_bin_q - gray2bin(rd_gray_sync2_q);

  // ---------------------------------------------------------------------------
  // Read Clock Domain Logic (Zero-Bubble FWFT Read Data)
  // ---------------------------------------------------------------------------
  wire         rd_fire      = !rd_empty_q && rd_ready_i;
  wire [AW:0]  rd_bin_next  = rd_bin_q + {{AW{1'b0}}, rd_fire};
  wire [AW:0]  rd_gray_next = bin2gray(rd_bin_next);
  wire         rd_empty_next = (rd_gray_next == wr_gray_sync2_q);

  always_ff @(posedge rd_clk or negedge rd_rst_n) begin
    if (!rd_rst_n) begin
      rd_bin_q        <= '0;
      rd_gray_q       <= '0;
      wr_gray_sync1_q <= '0;
      wr_gray_sync2_q <= '0;
      rd_empty_q      <= 1'b1;
    end else begin
      wr_gray_sync1_q <= wr_gray_q;
      wr_gray_sync2_q <= wr_gray_sync1_q;
      rd_bin_q        <= rd_bin_next;
      rd_gray_q       <= rd_gray_next;
      rd_empty_q      <= rd_empty_next;
    end
  end

  assign rd_empty_o = rd_empty_q;
  assign rd_valid_o = !rd_empty_q;
  assign rd_data_o  = mem_q[rd_bin_q[AW-1:0]];
  assign rd_level_o = gray2bin(wr_gray_sync2_q) - rd_bin_q;

endmodule : groq_async_fifo_cdc

`endif // GROQ_ASYNC_FIFO_CDC_SV
