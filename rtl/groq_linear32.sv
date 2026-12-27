// Autonomous 16-row by 32-column signed dot service. The caller presents
// 16 weight and 16 activation rows per chip on the requested beat. The
// physical matrix service DMA, SRAM, MXM, VXM, C2C and MEM_E paths are used.
module groq_linear32 #(parameter bit P_PROGRAM=0) (
    input logic clk,rst_n,go_i,inject_i,
    output logic [2:0] chip_o,
    output logic [4:0] beat_o,
    input logic [127:0] word_i,
    output logic valid_o,done_o,bad_o,
    output logic [6:0] row_o,
    output logic [31:0][31:0] dots_o,
    output logic [7:0] fired_o,commit_o,crc_o,
    input logic imem_we_i `ifndef SYNTHESIS = 1'b0 `endif,
    input logic [10:0] imem_addr_i `ifndef SYNTHESIS = '0 `endif,
    input logic [143:0] imem_data_i `ifndef SYNTHESIS = '0 `endif
);
    typedef enum logic [2:0] {IDLE,DESC,DATA,WAIT_DMA,START,RUN,DRAIN} state_t;
    state_t state;
    logic [5:0] tx;
    logic [3:0] seq_num,reduced;
    logic [7:0] request,grant,resp,accept;
    logic [7:0][2:0] dst,origin;
    logic [7:0][9:0] address;
    logic [7:0][31:0] tag,returned;
    logic [7:0][127:0] result;
    logic [15:0] parity;
    logic [127:0] desc;
    logic desc_ok,data_ok,dma_done,can_rearm,engine_error,gather_error,error;
    logic [11:0] corrupt;
    assign bad_o=engine_error || gather_error || error;
    assign done_o=state==DRAIN && can_rearm;
    assign request={8{state==RUN && tx<48}};
    assign fired_o=request & grant;
    always_comb begin
        desc=0;desc[1:0]=1;desc[31:24]=1;desc[39:32]=32;
        for(int j=0;j<16;j++) parity[j]=^word_i[j*8+:8];
        for(int s=0;s<8;s++) begin
            dst[s]=3'((s+1)%8);
            address[s]=10'd16+10'(tx)/10'd3;
            tag[s]={19'd0,seq_num,7'(tx/3),2'(tx%3)};
        end
    end
    wire unused_issue_slot,unused_local_ready;
    wire [8:0] unused_top1;
    groq_matvec_cluster #(.ACC_BYTES(1),.P_PROGRAM(P_PROGRAM)) engine(
        .imem_we_i(imem_we_i),.imem_addr_i(imem_addr_i),.imem_data_i(imem_data_i),
        .clk(clk),.rst_n(rst_n),.start_i(state==START),.rearm_i(state==DRAIN),
        .rearm_ready_o(can_rearm),.dma_chip_i(chip_o),.dma_desc_valid_i(state==DESC),
        .dma_data_valid_i(state==DATA),.dma_desc_i(desc),.dma_data_i(word_i),
        .dma_parity_i(parity),.dma_desc_ready_o(desc_ok),.dma_data_ready_o(data_ok),
        .dma_done_o(dma_done),.link_delay_i(8'd0),.inject_crc_i({8{corrupt[11]}}),
        .req_valid_i(request),.req_ready_o(grant),.req_dst_i(dst),.req_row_i(address),
        .req_tag_i(tag),.rsp_valid_o(resp),.rsp_ready_i(accept),.rsp_src_o(origin),
        .rsp_tag_o(returned),.rsp_data_o(result),.commit_o(commit_o),.crc_o(crc_o),
        .local_write_i(1'b0),.local_ready_o(unused_local_ready),.local_row_i(6'd0),
        .local_data_i('0),.local_bank_i(2'd0),.ping_i(1'b0),.tail_load_i(1'b0),
        .issue_slot_o(unused_issue_slot),.fatal_o(engine_error));
    groq_head_reduce gather(.clk(clk),.rst_n(rst_n),.valid_i(resp),.ready_o(accept),
        .src_i(origin),.tag_i(returned),.data_i(result),.valid_o(valid_o),.ready_i(1'b1),
        .tile_o(reduced),.row_o(row_o),.logits_o(dots_o),.single_i(1'b0),.top1_o(unused_top1),.fault_o(gather_error));
    always_ff @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin state<=IDLE;tx<=0;seq_num<=0;chip_o<=0;beat_o<=0;error<=0;corrupt<=0;end
        else begin
            corrupt<={corrupt[10:0],inject_i && (&fired_o) && tx==13};
            if((|fired_o && !(&fired_o)) || (|resp && state!=RUN) ||
               (valid_o && reduced!=seq_num) || (go_i && state!=IDLE)) error<=1;
            case(state)
                IDLE: if(go_i) state<=DESC;
                DESC: if(desc_ok) state<=DATA;
                DATA: if(data_ok) begin beat_o<=beat_o+1'b1;if(beat_o==31)state<=WAIT_DMA;end
                WAIT_DMA: if(dma_done) begin chip_o<=chip_o+1'b1;state<=chip_o==7 ? START : DESC;end
                START: begin tx<=0;state<=RUN;end
                RUN: begin
                    if(&fired_o) tx<=tx+1'b1;
                    if(valid_o && row_o==15) begin
                        if(tx!=48) error<=1;
                        state<=DRAIN;
                    end
                end
                DRAIN: if(can_rearm) begin state<=IDLE;seq_num<=seq_num+1'b1;end
                default:error<=1;
            endcase
        end
    end
endmodule
