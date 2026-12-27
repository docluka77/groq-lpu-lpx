// Eight independent 144b slots. A host write to slot zero starts a sparse
// row by clearing the seven other slots. The original ICU owns every PC,
// NOP timer and halt bit. Only a matrix reservation or output stall gates it.
module groq_native_imem(
    input logic clk,rst_n,enable_i,we_i,
    input logic [17:0] address_i,
    input logic [143:0] data_i,
    output logic [7:0][143:0] slots_o,
    output logic [7:0] valid_o,
    output logic [15:0] pc_o,
    output logic [15:0] drain_addr_o,
    output logic drain_o,halt_o,fault_o
);
    logic [7:0][143:0] image[0:32767];
    wire [7:0][143:0] fetch;
    wire [7:0][15:0] pc,unused_timers;
    wire [7:0][7:0] unused_rows;
    wire [7:0] unused_fetch,halted,unused_wait,unused_mask;
    wire unused_release,drift;
    wire [15:0] unused_count,unused_deskew;
    wire [63:0] unused_time,unused_aligned;
    assign pc_o=pc[0];
    assign halt_o=&halted;
    assign fault_o=drift || pc_o[15] || pc!={8{pc_o}} || (|valid_o && !(&valid_o));
    assign drain_o=(fetch[7][135:132]==groq_pkg::MEM_READ_WEST);
    assign drain_addr_o=fetch[7][71:56];
    always_ff @(posedge clk) if(we_i) begin
        if(address_i[2:0]==0) image[address_i[17:3]]<={1008'd0,data_i};
        else image[address_i[17:3]][address_i[2:0]]<=data_i;
    end
    for(genvar k=0;k<8;k++) begin : banks
        assign fetch[k]=image[pc[k][14:0]][k];
    end
    groq_icu_slice icu(.clk(clk),.rst_n(rst_n),.icu_enable_i(enable_i),
        .imem_vliw_bundle_i(fetch),.imem_fetch_en_o(unused_fetch),.pc_slice_o(pc),
        .slice_vliw_valid_o(valid_o),.slice_vliw_bundle_o(slots_o),
        .slice_nop_timer_o(unused_timers),.slice_halted_o(halted),
        .slice_notify_ready_i('0),.barrier_waiting_o(unused_wait),
        .barrier_ready_mask_o(unused_mask),.barrier_release_pulse_o(unused_release),
        .barrier_release_cnt_o(unused_count),.realsync_ext_adj_en_i(1'b0),
        .realsync_ext_adj_val_i('0),.realsync_cycle_cnt_o(unused_time),
        .realsync_deskew_offset_o(unused_deskew),.realsync_aligned_time_o(unused_aligned),
        .realsync_drift_fault_o(drift),.pc_row_o(unused_rows));
endmodule
