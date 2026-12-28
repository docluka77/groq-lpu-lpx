// Independent byte parity invariant across every storage entry. Both clocks,
// both resets after initialization and all bus inputs are otherwise free.
module axis_fifo_parity (
    input logic core_clk, s_axis_aclk, core_rst_n, s_axis_aresetn,
    input logic s_axis_tvalid, s_axis_tlast,
    input logic [127:0] s_axis_tdata,
    input logic [15:0] s_axis_tkeep,
    input logic [1:0] s_axis_tuser,
    input logic dma_desc_push_ready_i, dma_payload_ready_i
);
    wire s_axis_tready, dma_payload_valid_o, dma_desc_push_valid_o;
    wire [127:0] dma_desc_push_data_o, dma_payload_data_o;
    wire [15:0] dma_payload_parity_o, axis_pkts_rx_o, axis_beats_rx_o;
    wire cdc_fifo_full_o, cdc_fifo_empty_o;
    groq_axis_dma_bridge #(.P_ASYNC_CDC(1), .P_FIFO_ADDR_W(3)) dut (.*);

    for (genvar r=0; r<8; r++) begin : rows
        wire [146:0] word = dut.gen_async_cdc.u_cdc_fifo.mem_q[r];
        for (genvar b=0; b<16; b++) begin : bytes
            always_comb assert (word[131+b] == ^word[8*b+:8]);
        end
    end
    for (genvar b=0; b<16; b++) begin : checker_bytes
        wire parity = ^dma_payload_data_o[8*b+:8];
        wire flip = (b == 0) && dut.core_rx_pack[130];
        always_comb assert (dma_payload_parity_o[b] == (parity ^ flip));
    end
    always_comb begin
        cover (core_rst_n && dma_payload_valid_o && !dma_payload_ready_i &&
               dut.core_rx_pack[130] && |dma_payload_data_o);
        cover (core_rst_n && dma_payload_valid_o && dma_payload_ready_i &&
               !dut.core_rx_pack[130] && |dma_payload_parity_o);
    end
endmodule
