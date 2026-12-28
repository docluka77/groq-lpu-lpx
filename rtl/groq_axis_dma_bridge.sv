// =============================================================================
// File: rtl/groq_axis_dma_bridge.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Industry-Standard AMBA AXI4-Stream (128-Bit) Host Ingress Bridge
//              for groq_pcie_c2c_dma with Optional Dual-Clock Async CDC FIFO.
//              Packet Protocol:
//                - Beat 0 of each packet (or any beat with s_axis_tuser[0]=1)
//                  carries a 128-bit Scatter-Gather DMA Descriptor.
//                - Subsequent beats through s_axis_tlast=1 carry 128-bit DMA
//                  payload vectors; 16-bit byte-wise even parity is generated
//                  automatically in hardware (s_axis_tuser[1]=1 injects a
//                  1-bit parity fault for end-to-end RAS testing).
//              Supports P_ASYNC_CDC=1 (independent s_axis_aclk <-> core_clk)
//              or P_ASYNC_CDC=0 (zero-latency synchronous bypass).
// =============================================================================
`ifndef GROQ_AXIS_DMA_BRIDGE_SV
`define GROQ_AXIS_DMA_BRIDGE_SV

module groq_axis_dma_bridge #(
  parameter bit          P_ASYNC_CDC    = 1'b1,
  parameter int unsigned P_FIFO_ADDR_W  = 3,
  parameter int unsigned P_STREAM_WIDTH = 128
) (
  // Host AMBA AXI4-Stream Slave Interface (PCIe Gen5 / NVLink-C2C Clock Domain)
  input  logic                      s_axis_aclk,
  input  logic                      s_axis_aresetn,
  input  logic                      s_axis_tvalid,
  output logic                      s_axis_tready,
  input  logic [P_STREAM_WIDTH-1:0] s_axis_tdata,
  input  logic [15:0]               s_axis_tkeep,
  input  logic                      s_axis_tlast,
  input  logic [1:0]                s_axis_tuser, // [0]=force_desc, [1]=inject_par_err

  // LPU Core DMA Interface (Deterministic Core Clock Domain)
  input  logic                      core_clk,
  input  logic                      core_rst_n,

  output logic                      dma_desc_push_valid_o,
  output logic [127:0]              dma_desc_push_data_o,
  input  logic                      dma_desc_push_ready_i,

  output logic                      dma_payload_valid_o,
  output logic [P_STREAM_WIDTH-1:0] dma_payload_data_o,
  output logic [15:0]               dma_payload_parity_o,
  input  logic                      dma_payload_ready_i,

  // CDC & Protocol Telemetry
  output logic                      cdc_fifo_full_o,
  output logic                      cdc_fifo_empty_o,
  output logic [15:0]               axis_pkts_rx_o,
  output logic [15:0]               axis_beats_rx_o
);

  localparam int unsigned PACK_W = P_STREAM_WIDTH + 3; // {tuser[1:0], tlast, tdata[127:0]}

  function automatic logic [15:0] calc_even_parity16(input logic [P_STREAM_WIDTH-1:0] d);
    logic [15:0] p;
    begin
      for (int i = 0; i < 16; i++) begin
        p[i] = ^d[i*8 +: 8];
      end
      calc_even_parity16 = p;
    end
  endfunction

  // ---------------------------------------------------------------------------
  // 1. Optional Dual-Clock Async CDC Stage (s_axis_aclk -> core_clk)
  // ---------------------------------------------------------------------------
  wire [PACK_W-1:0] ingress_pack = {s_axis_tuser, s_axis_tlast, s_axis_tdata};

  logic              core_rx_valid;
  logic [PACK_W-1:0] core_rx_pack;
  logic              core_rx_ready;
  logic [15:0]       rx_parity;

  generate
    if (P_ASYNC_CDC) begin : gen_async_cdc
      logic                   wr_rst_sync_n;
      logic                   fifo_wr_ready;
      logic [P_FIFO_ADDR_W:0] wr_lvl_unused, rd_lvl_unused;

      // Commercial CDC Reset Coupling: soft-resetting core_rst_n asynchronously
      // resets BOTH sides of the dual-clock Gray FIFO to (wr=0, rd=0), preventing
      // pointer desynchronization or stale ghost replay across clock domains.
      groq_rst_sync #(.P_STAGES(2)) u_wr_rst_sync (
        .clk          (s_axis_aclk),
        .raw_rst_n_i  (s_axis_aresetn),
        .soft_rst_i   (!core_rst_n),
        .scan_mode_i  (1'b0),
        .rst_sync_n_o (wr_rst_sync_n)
      );

      // Store byte parity with the same write enable and address as the beat.
      // The DMA checker independently recomputes it on the core side. Keep
      // TUSER fault injection downstream so it also exercises that checker.
      groq_async_fifo_cdc #(
        .P_DATA_W (PACK_W + 16),
        .P_ADDR_W (P_FIFO_ADDR_W)
      ) u_cdc_fifo (
        .wr_clk     (s_axis_aclk),
        .wr_rst_n   (wr_rst_sync_n),
        .wr_valid_i (s_axis_tvalid && wr_rst_sync_n),
        .wr_data_i  ({calc_even_parity16(s_axis_tdata), ingress_pack}),
        .wr_ready_o (fifo_wr_ready),
        .wr_full_o  (cdc_fifo_full_o),
        .wr_level_o (wr_lvl_unused),
        .rd_clk     (core_clk),
        .rd_rst_n   (core_rst_n),
        .rd_valid_o (core_rx_valid),
        .rd_data_o  ({rx_parity, core_rx_pack}),
        .rd_ready_i (core_rx_ready),
        .rd_empty_o (cdc_fifo_empty_o),
        .rd_level_o (rd_lvl_unused)
      );
      assign s_axis_tready = wr_rst_sync_n && fifo_wr_ready;
      wire _unused_lvl = &{1'b0, wr_lvl_unused, rd_lvl_unused};
    end else begin : gen_sync_bypass
      assign core_rx_valid    = s_axis_tvalid;
      assign core_rx_pack     = ingress_pack;
      assign rx_parity        = calc_even_parity16(core_rx_pack[P_STREAM_WIDTH-1:0]);
      assign s_axis_tready    = core_rx_ready;
      assign cdc_fifo_full_o  = !core_rx_ready;
      assign cdc_fifo_empty_o = !s_axis_tvalid;
      wire _unused_sync_clk   = &{1'b0, s_axis_aclk, s_axis_aresetn};
    end
  endgenerate

  // ---------------------------------------------------------------------------
  // 2. Core-Domain Packet Framing FSM (Descriptor Header -> Payload Burst)
  // ---------------------------------------------------------------------------
  wire [P_STREAM_WIDTH-1:0] rx_tdata = core_rx_pack[P_STREAM_WIDTH-1:0];
  wire                      rx_tlast = core_rx_pack[P_STREAM_WIDTH];
  wire [1:0]                rx_tuser = core_rx_pack[P_STREAM_WIDTH+2 : P_STREAM_WIDTH+1];

  logic in_payload_q;
  wire  is_desc_beat = (!in_payload_q) || rx_tuser[0];

  assign dma_desc_push_valid_o = core_rx_valid && is_desc_beat;
  assign dma_desc_push_data_o  = rx_tdata;

  assign dma_payload_valid_o   = core_rx_valid && !is_desc_beat;
  assign dma_payload_data_o    = rx_tdata;
  assign dma_payload_parity_o  = rx_parity ^ {15'd0, rx_tuser[1]};

  assign core_rx_ready         = is_desc_beat ? dma_desc_push_ready_i : dma_payload_ready_i;

  wire beat_accepted = core_rx_valid && core_rx_ready;

  always_ff @(posedge core_clk or negedge core_rst_n) begin
    if (!core_rst_n) begin
      in_payload_q    <= 1'b0;
      axis_pkts_rx_o  <= 16'd0;
      axis_beats_rx_o <= 16'd0;
    end else if (beat_accepted) begin
      axis_beats_rx_o <= axis_beats_rx_o + 16'd1;
      if (rx_tlast) begin
        in_payload_q   <= 1'b0;
        axis_pkts_rx_o <= axis_pkts_rx_o + 16'd1;
      end else if (is_desc_beat) begin
        in_payload_q <= 1'b1;
      end
    end
  end

  wire _unused_tkeep = &{1'b0, s_axis_tkeep};

`ifdef FORMAL
  // Synchronous-mode protocol safety proofs (dual-clock CDC proved separately)
  logic        f_past_valid;
  logic        f_prev_rst_n;
  logic        f_prev_acc, f_prev_last;
  logic [15:0] f_prev_pkts, f_prev_beats;
  initial begin
    f_past_valid = 1'b0;
    f_prev_rst_n = 1'b0;
    f_prev_acc   = 1'b0;
    f_prev_last  = 1'b0;
    f_prev_pkts  = 16'd0;
    f_prev_beats = 16'd0;
  end

  always @(posedge core_clk) begin
    f_past_valid <= 1'b1;
    f_prev_rst_n <= core_rst_n;
    f_prev_acc   <= beat_accepted;
    f_prev_last  <= rx_tlast;
    f_prev_pkts  <= axis_pkts_rx_o;
    f_prev_beats <= axis_beats_rx_o;
  end

  always_comb begin
    // 1. Strict mutual exclusion between descriptor push and payload beat
    assert (!(dma_desc_push_valid_o && dma_payload_valid_o));
    // 2. When clean parity requested (tuser[1]==0), parity output matches byte-wise XOR
    if (dma_payload_valid_o && !rx_tuser[1]) begin
      assert (dma_payload_parity_o == calc_even_parity16(dma_payload_data_o));
    end
    // 3. No spurious outputs when ingress idle
    if (!core_rx_valid) begin
      assert (!dma_desc_push_valid_o && !dma_payload_valid_o);
    end
  end

  always @(posedge core_clk) begin
    if (f_past_valid && core_rst_n && f_prev_rst_n) begin
      // 4. Packet termination (tlast) always returns FSM cleanly to descriptor state
      if (f_prev_acc && f_prev_last) begin
        assert (in_payload_q == 1'b0);
        assert (axis_pkts_rx_o == (f_prev_pkts + 16'd1));
      end
      // 5. Monotonic beat count on every accepted beat
      if (f_prev_acc) begin
        assert (axis_beats_rx_o == (f_prev_beats + 16'd1));
      end
    end
  end
`endif

endmodule : groq_axis_dma_bridge

`endif // GROQ_AXIS_DMA_BRIDGE_SV
