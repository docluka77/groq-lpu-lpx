// Feed the reset assumption through the native formal reader. The first state
// has both asynchronous resets asserted. Neither clock is constrained.
module axis_fifo_env (
    input logic core_clk, s_axis_aclk, core_rst_n, s_axis_aresetn,
    input logic s_axis_tvalid, s_axis_tlast,
    input logic [127:0] s_axis_tdata,
    input logic [15:0] s_axis_tkeep,
    input logic [1:0] s_axis_tuser,
    input logic dma_desc_push_ready_i, dma_payload_ready_i
);
    always @* if ($initstate) assume (!core_rst_n && !s_axis_aresetn);
    axis_fifo_parity proof (.*);
endmodule
