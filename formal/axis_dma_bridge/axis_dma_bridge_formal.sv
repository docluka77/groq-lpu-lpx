`timescale 1ns/1ps

// Formal Proof Harness for AMBA AXI4-Stream DMA Bridge (rtl/groq_axis_dma_bridge.sv)
// + 2-FF DFT-Bypassed Reset Synchronizer (rtl/groq_rst_sync.sv)
module axis_dma_bridge_formal (
  input  logic         clk,
  input  logic         rst_n,
  input  logic         soft_rst_i,
  input  logic         scan_mode_i,
  input  logic         s_axis_tvalid,
  input  logic [127:0] s_axis_tdata,
  input  logic [15:0]  s_axis_tkeep,
  input  logic         s_axis_tlast,
  input  logic [1:0]   s_axis_tuser,
  input  logic         dma_desc_push_ready_i,
  input  logic         dma_payload_ready_i
);
  logic rst_sync_n;

  groq_rst_sync #(.P_STAGES(2)) u_rst_sync (
    .clk          (clk),
    .raw_rst_n_i  (rst_n),
    .soft_rst_i   (soft_rst_i),
    .scan_mode_i  (scan_mode_i),
    .rst_sync_n_o (rst_sync_n)
  );

  logic         s_axis_tready;
  logic         dma_desc_push_valid_o;
  logic [127:0] dma_desc_push_data_o;
  logic         dma_payload_valid_o;
  logic [127:0] dma_payload_data_o;
  logic [15:0]  dma_payload_parity_o;
  logic         cdc_fifo_full_o, cdc_fifo_empty_o;
  logic [15:0]  axis_pkts_rx_o, axis_beats_rx_o;

  groq_axis_dma_bridge #(
    .P_ASYNC_CDC    (1'b0),
    .P_FIFO_ADDR_W  (2),
    .P_STREAM_WIDTH (128)
  ) u_bridge (
    .s_axis_aclk           (clk),
    .s_axis_aresetn        (rst_n),
    .s_axis_tvalid         (s_axis_tvalid),
    .s_axis_tready         (s_axis_tready),
    .s_axis_tdata          (s_axis_tdata),
    .s_axis_tkeep          (s_axis_tkeep),
    .s_axis_tlast          (s_axis_tlast),
    .s_axis_tuser          (s_axis_tuser),
    .core_clk              (clk),
    .core_rst_n            (rst_n),
    .dma_desc_push_valid_o (dma_desc_push_valid_o),
    .dma_desc_push_data_o  (dma_desc_push_data_o),
    .dma_desc_push_ready_i (dma_desc_push_ready_i),
    .dma_payload_valid_o   (dma_payload_valid_o),
    .dma_payload_data_o    (dma_payload_data_o),
    .dma_payload_parity_o  (dma_payload_parity_o),
    .dma_payload_ready_i   (dma_payload_ready_i),
    .cdc_fifo_full_o       (cdc_fifo_full_o),
    .cdc_fifo_empty_o      (cdc_fifo_empty_o),
    .axis_pkts_rx_o        (axis_pkts_rx_o),
    .axis_beats_rx_o       (axis_beats_rx_o)
  );

  // AMBA AXI4-Stream Master Protocol Assumption (stable payload while stalled)
  logic         f_past_valid = 1'b0;
  logic         f_stalled_q;
  logic [127:0] f_prev_tdata_q;
  logic         f_prev_tlast_q;
  logic [1:0]   f_prev_tuser_q;

  always @(posedge clk) begin
    f_past_valid <= 1'b1;
    if (!rst_n) begin
      f_stalled_q    <= 1'b0;
      f_prev_tdata_q <= 128'd0;
      f_prev_tlast_q <= 1'b0;
      f_prev_tuser_q <= 2'd0;
    end else begin
      f_stalled_q    <= s_axis_tvalid && !s_axis_tready;
      f_prev_tdata_q <= s_axis_tdata;
      f_prev_tlast_q <= s_axis_tlast;
      f_prev_tuser_q <= s_axis_tuser;
    end
  end

  always_comb begin
    if (!f_past_valid) assume (!rst_n);
    if (rst_n && f_stalled_q) begin
      assume (s_axis_tvalid == 1'b1);
      assume (s_axis_tdata  == f_prev_tdata_q);
      assume (s_axis_tlast  == f_prev_tlast_q);
      assume (s_axis_tuser  == f_prev_tuser_q);
    end
  end

  // Protocol & Handshake Equivalence Assertions
  always @(posedge clk) begin
    if (rst_n) begin
      // Handshake conservation: every accepted AXI-S beat fires exactly 1 desc OR 1 payload beat
      assert ((s_axis_tvalid && s_axis_tready) ==
              ((dma_desc_push_valid_o && dma_desc_push_ready_i) ^
               (dma_payload_valid_o   && dma_payload_ready_i)));
      // Fault-injection bit tuser[1]=1 guarantees non-zero parity mismatch on payload beat
      if (dma_payload_valid_o && s_axis_tuser[1]) begin
        assert (dma_payload_parity_o != u_bridge.calc_even_parity16(dma_payload_data_o));
      end
    end
  end
endmodule
