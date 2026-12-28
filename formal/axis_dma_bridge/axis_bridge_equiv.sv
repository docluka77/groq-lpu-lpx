// Side-by-side transition systems. Every external output bit must match,
// including the data on stalled and invalid beats. No forced storage faults.
module axis_bridge_equiv (
    input logic core_clk, s_axis_aclk, core_rst_n, s_axis_aresetn,
    input logic s_axis_tvalid, s_axis_tlast,
    input logic [127:0] s_axis_tdata,
    input logic [15:0] s_axis_tkeep,
    input logic [1:0] s_axis_tuser,
    input logic dma_desc_push_ready_i, dma_payload_ready_i
);
`ifdef BRIDGE_ASYNC
    localparam bit ASYNC = 1;
`else
    localparam bit ASYNC = 0;
`endif
    wire s_axis_tready, dma_desc_push_valid_o, dma_payload_valid_o;
    wire [127:0] dma_desc_push_data_o, dma_payload_data_o;
    wire [15:0] dma_payload_parity_o, axis_pkts_rx_o, axis_beats_rx_o;
    wire cdc_fifo_full_o, cdc_fifo_empty_o;
    wire ready, desc_valid, payload_valid, full, empty;
    wire [127:0] desc, data;
    wire [15:0] parity, packets, beats;

    groq_axis_dma_bridge #(.P_ASYNC_CDC(ASYNC), .P_FIFO_ADDR_W(3)) dut (.*);
    bridge_reference #(.P_ASYNC_CDC(ASYNC), .P_FIFO_ADDR_W(3)) gold (
        .s_axis_tready(ready), .dma_desc_push_valid_o(desc_valid),
        .dma_desc_push_data_o(desc), .dma_payload_valid_o(payload_valid),
        .dma_payload_data_o(data), .dma_payload_parity_o(parity),
        .cdc_fifo_full_o(full), .cdc_fifo_empty_o(empty),
        .axis_pkts_rx_o(packets), .axis_beats_rx_o(beats), .*
    );

    always_comb begin
        assert ({ready, desc_valid, desc, payload_valid, data, parity, full, empty, packets, beats}
             == {s_axis_tready, dma_desc_push_valid_o, dma_desc_push_data_o,
                 dma_payload_valid_o, dma_payload_data_o, dma_payload_parity_o,
                 cdc_fifo_full_o, cdc_fifo_empty_o, axis_pkts_rx_o, axis_beats_rx_o});
        assert (gold.in_payload_q == dut.in_payload_q);
    end
    // Strengthen induction on the data relation and the parity extension.
    if (ASYNC) begin : storage
        // Prove matching reset and pointer state. Equal outputs alone do
        // not imply identical hidden pointers when several rows coincide.
        always_comb begin
            assert (gold.gen_async_cdc.u_wr_rst_sync.sync_ff_q ==
                    dut.gen_async_cdc.u_wr_rst_sync.sync_ff_q);
            assert (gold.gen_async_cdc.u_wr_rst_sync.sync_out_q ==
                    dut.gen_async_cdc.u_wr_rst_sync.sync_out_q);
            assert (gold.gen_async_cdc.u_cdc_fifo.wr_bin_q ==
                    dut.gen_async_cdc.u_cdc_fifo.wr_bin_q);
            assert (gold.gen_async_cdc.u_cdc_fifo.rd_bin_q ==
                    dut.gen_async_cdc.u_cdc_fifo.rd_bin_q);
            assert (gold.gen_async_cdc.u_cdc_fifo.wr_gray_q ==
                    dut.gen_async_cdc.u_cdc_fifo.wr_gray_q);
            assert (gold.gen_async_cdc.u_cdc_fifo.rd_gray_q ==
                    dut.gen_async_cdc.u_cdc_fifo.rd_gray_q);
            assert (gold.gen_async_cdc.u_cdc_fifo.wr_gray_sync1_q ==
                    dut.gen_async_cdc.u_cdc_fifo.wr_gray_sync1_q);
            assert (gold.gen_async_cdc.u_cdc_fifo.wr_gray_sync2_q ==
                    dut.gen_async_cdc.u_cdc_fifo.wr_gray_sync2_q);
            assert (gold.gen_async_cdc.u_cdc_fifo.rd_gray_sync1_q ==
                    dut.gen_async_cdc.u_cdc_fifo.rd_gray_sync1_q);
            assert (gold.gen_async_cdc.u_cdc_fifo.rd_gray_sync2_q ==
                    dut.gen_async_cdc.u_cdc_fifo.rd_gray_sync2_q);
            assert (gold.gen_async_cdc.u_cdc_fifo.wr_full_q ==
                    dut.gen_async_cdc.u_cdc_fifo.wr_full_q);
            assert (gold.gen_async_cdc.u_cdc_fifo.rd_empty_q ==
                    dut.gen_async_cdc.u_cdc_fifo.rd_empty_q);
        end
        for (genvar k=0; k<8; k++) begin : rows
            wire [146:0] row = dut.gen_async_cdc.u_cdc_fifo.mem_q[k];
            always_comb assert (row[130:0] == gold.gen_async_cdc.u_cdc_fifo.mem_q[k]);
            for (genvar i=0; i<16; i++) begin : bytes
                always_comb assert (row[131+i] == ^row[i*8+:8]);
            end
        end
    end
endmodule
