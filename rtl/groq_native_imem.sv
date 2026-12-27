`include "groq_banked_sram.sv"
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
    wire [7:0] bad_op;
    wire [7:0][143:0] fetch;
    wire [7:0][15:0] pc,timers;
    wire [7:0][7:0] unused_rows;
    wire [7:0] fetch_en,halted,unused_wait,unused_mask;
    wire unused_release,drift;
    wire [15:0] unused_count,unused_deskew;
    wire [63:0] unused_time,unused_aligned;
    assign pc_o=pc[0];
    assign halt_o=&halted;
    assign fault_o=(|bad_op) || drift || pc_o[15] || pc!={8{pc_o}} || (|valid_o && !(&valid_o));
    assign drain_o=(fetch[7][135:132]==groq_pkg::MEM_READ_WEST);
    assign drain_addr_o=fetch[7][71:56];
    // This compiled profile supports sequential, DELAY and HALT. Fetch
    // PC+1 on the last timer tick even if issue is currently disabled.
    for(genvar k=0;k<8;k++) begin : banks
        wire [3:0] op=fetch[k][139:136];
        wire delay_pc=op==groq_pkg::ICU_NOP_DELAY && |fetch[k][87:72];
        wire advance=timers[k]==1 || (valid_o[k] && !delay_pc && op!=groq_pkg::ICU_HALT);
        wire [14:0] next_pc=rst_n ? pc[k][14:0]+15'(advance) : 15'd0;
        wire select_slot=address_i[2:0]==3'(k);
        wire wr=we_i && (address_i[2:0]==0 || select_slot);
        assign bad_op[k]=fetch_en[k] && op!=groq_pkg::ICU_NOP &&
            op!=groq_pkg::ICU_NOP_DELAY && op!=groq_pkg::ICU_HALT;
        groq_banked_sram #(.W(144),.AW(15)) bank(.clk(clk),.en_i(wr || !we_i),
            .we_i(wr),.addr_i(wr ? address_i[17:3] : next_pc),
            .data_i(select_slot ? data_i : 144'b0),.data_o(fetch[k]));
    end
    groq_icu_slice icu(.clk(clk),.rst_n(rst_n),.icu_enable_i(enable_i),
        .imem_vliw_bundle_i(fetch),.imem_fetch_en_o(fetch_en),.pc_slice_o(pc),
        .slice_vliw_valid_o(valid_o),.slice_vliw_bundle_o(slots_o),
        .slice_nop_timer_o(timers),.slice_halted_o(halted),
        .slice_notify_ready_i('0),.barrier_waiting_o(unused_wait),
        .barrier_ready_mask_o(unused_mask),.barrier_release_pulse_o(unused_release),
        .barrier_release_cnt_o(unused_count),.realsync_ext_adj_en_i(1'b0),
        .realsync_ext_adj_val_i('0),.realsync_cycle_cnt_o(unused_time),
        .realsync_deskew_offset_o(unused_deskew),.realsync_aligned_time_o(unused_aligned),
        .realsync_drift_fault_o(drift),.pc_row_o(unused_rows));
endmodule
