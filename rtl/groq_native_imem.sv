`include "groq_banked_sram.sv"
// Native lockstep ICU. General independent-PC programs still use groq_icu_slice.
// One synchronous response followed by one issue register per 144-bit slot.
// Hold the response by re-reading its address: a disabled 1RW macro can drive X.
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
    wire [7:0][143:0] fetch;
    logic [7:0][143:0] issue_q;
    logic returned_q,full_q,halt_q;
    logic [15:0] pc_q,timer_q;
    logic [14:0] response_addr_q,next_addr_q;
    wire [3:0] op=issue_q[0][139:136];
    wire [15:0] ticks=issue_q[0][87:72];
    wire [7:0] mismatch;
    wire delay_op=op==groq_pkg::ICU_NOP_DELAY;
    wire stop_op=op==groq_pkg::ICU_HALT;
    wire illegal=(op!=groq_pkg::ICU_NOP && !delay_op && !stop_op) || |mismatch;
    wire ready=full_q && !halt_q && timer_q==0 && !pc_q[15];
    wire issue=ready && enable_i && !we_i && !illegal;
    wire wait_op=delay_op && |ticks;
    // Once dispatched the delay ticks in wall clocks, even under backpressure.
    wire advance=timer_q==1 || (issue && !wait_op && !stop_op);
    wire fill=!full_q || advance;
    wire [14:0] read_addr=fill ? next_addr_q : response_addr_q;

    assign pc_o=pc_q;
    assign halt_o=halt_q;
    assign valid_o={8{issue}};
    assign fault_o=pc_q[15] || (ready && illegal) || (we_i && rst_n);
    assign drain_o=ready && !illegal && issue_q[7][135:132]==groq_pkg::MEM_READ_WEST;
    assign drain_addr_o=issue_q[7][71:56];

    always_ff @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            returned_q<=0;full_q<=0;halt_q<=0;timer_q<=0;pc_q<=0;
            next_addr_q<=0;response_addr_q<=0;
        end else begin
            returned_q<=1;
            full_q<=returned_q;
            if(fill) begin
                response_addr_q<=next_addr_q;
                next_addr_q<=next_addr_q+1'b1;
            end
            if(advance) pc_q<=pc_q+1'b1;
            if(timer_q!=0) timer_q<=timer_q-1'b1;
            else if(issue && wait_op) timer_q<=ticks;
            if(issue && stop_op) halt_q<=1;
        end
    end

    for(genvar k=0;k<8;k++) begin : banks
        wire select_slot=address_i[2:0]==3'(k);
        wire wr=we_i && (address_i[2:0]==0 || select_slot);
        // Inactive payload is never decoded until full_q. No reset on 1152 bits.
        always_ff @(posedge clk) if(fill) issue_q[k]<=fetch[k];
        assign slots_o[k]=issue ? issue_q[k] : '0;
        assign mismatch[k]=(issue_q[k][139:136]!=op) ||
            (delay_op && issue_q[k][87:72]!=ticks);
        groq_banked_sram #(.W(144),.AW(15)) bank(.clk(clk),.en_i(wr || (!we_i && rst_n)),
            .we_i(wr),.addr_i(wr ? address_i[17:3] : read_addr),
            .data_i(select_slot ? data_i : 144'b0),.data_o(fetch[k]));
    end
endmodule
