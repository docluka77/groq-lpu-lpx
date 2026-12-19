`timescale 1ns/1ps

// Formal Multi-Clock Verification Harness for rtl/groq_async_fifo_cdc.sv
// Primary independent clocks (wr_clk, rd_clk) verified under SBY multiclock + clk2fflogic:
//   1. Zero Overflow & Zero Underflow across ALL arbitrary clock phase/frequency ratios
//   2. Strict 1-bit Gray-code pointer transitions on EVERY wr_clk & rd_clk edge
//   3. Exact 2-Value Arbitrary Symbolic Data Integrity & FIFO Ordering (d1 then d2)
module async_fifo_cdc_formal (
  input  logic       wr_clk,
  input  logic       rd_clk,
  input  logic       rst_n,
  input  logic       wr_valid_i,
  input  logic [7:0] wr_data_i,
  input  logic       rd_ready_i,
  input  logic [2:0] f_const_addr_i,
  input  logic [7:0] f_const_d1_i,
  input  logic [7:0] f_const_d2_i
);
  localparam int AW    = 2; // Depth = 4 for fast exhaustive 24-step SAT
  localparam int DEPTH = 4;

  // Enforce clean reset pulse at start of trace
  logic f_wr_seen_rst_q = 1'b0;
  logic f_rd_seen_rst_q = 1'b0;
  always @(posedge wr_clk) f_wr_seen_rst_q <= 1'b1;
  always @(posedge rd_clk) f_rd_seen_rst_q <= 1'b1;
  always_comb begin
    if (!f_wr_seen_rst_q || !f_rd_seen_rst_q) assume (!rst_n);
  end

  // Capture arbitrary symbolic contract constants during reset and hold steady
  logic [AW:0] f_addr1_q;
  logic [7:0]  f_d1_q, f_d2_q;
  always_ff @(posedge wr_clk) begin
    if (!rst_n) begin
      f_addr1_q <= f_const_addr_i[AW:0];
      f_d1_q    <= f_const_d1_i;
      f_d2_q    <= f_const_d2_i;
    end
  end

  logic        wr_ready_o, wr_full_o, rd_valid_o, rd_empty_o;
  logic [7:0]  rd_data_o;
  logic [AW:0] wr_level_o, rd_level_o;

  groq_async_fifo_cdc #(
    .P_DATA_W (8),
    .P_ADDR_W (AW)
  ) dut (
    .wr_clk     (wr_clk),
    .wr_rst_n   (rst_n),
    .wr_valid_i (wr_valid_i),
    .wr_data_i  (wr_data_i),
    .wr_ready_o (wr_ready_o),
    .wr_full_o  (wr_full_o),
    .wr_level_o (wr_level_o),
    .rd_clk     (rd_clk),
    .rd_rst_n   (rst_n),
    .rd_valid_o (rd_valid_o),
    .rd_data_o  (rd_data_o),
    .rd_ready_i (rd_ready_i),
    .rd_empty_o (rd_empty_o),
    .rd_level_o (rd_level_o)
  );

  wire [AW:0] f_addr2   = f_addr1_q + {{AW{1'b0}}, 1'b1};
  wire [AW:0] true_fill = dut.wr_bin_q - dut.rd_bin_q;

  // Bind symbolic payloads when writes occur at f_addr1_q and f_addr2
  always_comb begin
    if (rst_n && wr_valid_i && !wr_full_o) begin
      if (dut.wr_bin_q == f_addr1_q) assume (wr_data_i == f_d1_q);
      if (dut.wr_bin_q == f_addr2)   assume (wr_data_i == f_d2_q);
    end
  end

  // Write-domain exact Gray-code & contract write tracking
  logic [AW:0] prev_wr_gray_q;
  logic        wr_past_q;
  logic        saw_d1_wr_q, saw_d2_wr_q;
  wire  [AW:0] wr_gray_xor = dut.wr_gray_q ^ prev_wr_gray_q;

  always_ff @(posedge wr_clk or negedge rst_n) begin
    if (!rst_n) begin
      wr_past_q      <= 1'b0;
      prev_wr_gray_q <= '0;
      saw_d1_wr_q    <= 1'b0;
      saw_d2_wr_q    <= 1'b0;
    end else begin
      wr_past_q      <= 1'b1;
      prev_wr_gray_q <= dut.wr_gray_q;
      if (wr_valid_i && !wr_full_o) begin
        if (dut.wr_bin_q == f_addr1_q) saw_d1_wr_q <= 1'b1;
        if (dut.wr_bin_q == f_addr2)   saw_d2_wr_q <= 1'b1;
      end
    end
  end

  // Read-domain exact Gray-code & contract read tracking
  logic [AW:0] prev_rd_gray_q;
  logic        rd_past_q;
  logic        saw_d1_rd_q;
  wire  [AW:0] rd_gray_xor = dut.rd_gray_q ^ prev_rd_gray_q;

  always_ff @(posedge rd_clk or negedge rst_n) begin
    if (!rst_n) begin
      rd_past_q      <= 1'b0;
      prev_rd_gray_q <= '0;
      saw_d1_rd_q    <= 1'b0;
    end else begin
      rd_past_q      <= 1'b1;
      prev_rd_gray_q <= dut.rd_gray_q;
      if (rd_valid_o && rd_ready_i) begin
        if (dut.rd_bin_q == f_addr1_q) saw_d1_rd_q <= 1'b1;
      end
    end
  end

  // Global Cross-Domain Safety Invariants (Checked at EVERY step)
  always_comb begin
    if (rst_n) begin
      // Theorem 1: Zero Overflow & Zero Underflow across arbitrary clock ratios
      assert (true_fill <= (AW+1)'(DEPTH));
      assert (wr_ready_o == !wr_full_o);
      assert (rd_valid_o == !rd_empty_o);
      // Theorem 2: Exact 1-bit Gray-code transitions on both clock domains
      if (wr_past_q) begin
        assert ((wr_gray_xor & (wr_gray_xor - {{AW{1'b0}}, 1'b1})) == '0);
      end
      if (rd_past_q) begin
        assert ((rd_gray_xor & (rd_gray_xor - {{AW{1'b0}}, 1'b1})) == '0);
      end
      // Theorem 3: Exact Data Integrity & Strict FIFO Ordering for arbitrary (d1, d2)
      if (rd_valid_o && saw_d1_wr_q && !saw_d1_rd_q && (dut.rd_bin_q == f_addr1_q)) begin
        assert (rd_data_o == f_d1_q);
      end
      if (rd_valid_o && saw_d2_wr_q && saw_d1_rd_q && (dut.rd_bin_q == f_addr2)) begin
        assert (rd_data_o == f_d2_q);
      end
    end
  end
endmodule
