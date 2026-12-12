// Autonomous single-head, 16x16 Q5 block. Input order for each of eight
// streams: X, Wq, Wk, Wv, Wo, Wup, Wdown, 16 rows each. Only the final
// residual is exposed to the consumer. No intermediate host transfers.
module groq_causal_block(
    input logic clk, rst_n,
    input logic in_valid_i,
    input logic [127:0] in_data_i,
    output logic in_ready_o,
    output logic out_valid_o,
    output logic [127:0] out_data_o,
    output logic [2:0] out_stream_o,
    output logic [3:0] out_position_o,
    input logic out_ready_i,
    output logic fatal_o
);
    typedef enum logic [3:0] {LOAD, SELECT_OP, POST_SEND, POST_WAIT, DESC,
        PAYLOAD, DMA_END, START, EXEC, DRAIN, ADVANCE} state_t;
    state_t state;
    // Per-stream storage. Slots 7..10 are scratch. A matrix operation
    // reads all operands into the LPUs before reusing an input slot.
    logic [127:0] bank [0:7][0:10][0:15];
    logic [4:0] stage;
    logic [2:0] stream_id, input_index;
    logic [3:0] row_id, source_bank, weight_bank, write_bank;
    logic [4:0] beat;
    logic [1:0] op;
    logic matrix;
    logic [127:0] pdata,desc,dma_word;
    logic [15:0] parity;
    logic post_ready,post_valid,post_accept,desc_ready,data_ready,dma_done;
    logic can_rearm,failed,bad;
    logic [7:0] issue,grant,resp,accept,commit;
    logic [7:0][2:0] target,origin;
    logic [7:0][9:0] address;
    logic [7:0][31:0] tag,returned;
    logic [7:0][127:0] result;
    logic [7:0][4:0] issued,retired;
    logic [7:0] complete, rx_fire, rx_error;
    always_comb begin
        matrix=0; op=0; source_bank=0; weight_bank=0; write_bank=7;
        case(stage)
             7: begin op=0; source_bank=0; write_bank=7; end
             8: begin matrix=1; source_bank=7; weight_bank=1; write_bank=8; end
             9: begin matrix=1; source_bank=7; weight_bank=2; write_bank=9; end
            10: begin matrix=1; source_bank=7; weight_bank=3; write_bank=10; end
            11: begin matrix=1; source_bank=8; weight_bank=9; write_bank=8; end
            12: begin op=1; source_bank=8; write_bank=7; end
            13: begin matrix=1; source_bank=7; weight_bank=10; write_bank=8; end
            14: begin matrix=1; source_bank=8; weight_bank=4; write_bank=7; end
            15: begin op=2; source_bank=7; write_bank=0; end
            16: begin op=0; source_bank=0; write_bank=7; end
            17: begin matrix=1; source_bank=7; weight_bank=5; write_bank=8; end
            18: begin op=3; source_bank=8; write_bank=7; end
            19: begin matrix=1; source_bank=7; weight_bank=6; write_bank=8; end
            20: begin op=2; source_bank=8; write_bank=7; end
            default: ;
        endcase
    end
    assign fatal_o=failed || bad;
    assign in_ready_o=rst_n && state==LOAD && !fatal_o;
    assign out_valid_o=state==POST_WAIT && stage==20 && post_valid && !fatal_o;
    assign out_data_o=pdata;
    assign out_stream_o=stream_id;
    assign out_position_o=row_id;
    assign post_accept=state==POST_WAIT && (stage!=20 || out_ready_i) && !fatal_o;
    groq_block_vector post(.clk(clk),.rst_n(rst_n),.valid_i(state==POST_SEND),
        .ready_o(post_ready),.op_i(op),.position_i(row_id),
        .vector_i(bank[stream_id][source_bank][row_id]),
        .residual_i(bank[stream_id][0][row_id]),.valid_o(post_valid),
        .ready_i(post_accept),.result_o(pdata));
    always_comb begin
        desc='0; desc[1:0]=1; desc[31:24]=1; desc[39:32]=32;
        dma_word=bank[stream_id][beat[4] ? source_bank : weight_bank][beat[3:0]];
        if(stage==11 && !beat[4])
            for(int c=0;c<16;c++)
                dma_word[c*8+:8]=bank[stream_id][9][c][beat[3:0]*8+:8];
        for(int c=0;c<16;c++) parity[c]=^dma_word[8*c+:8];
    end
    for (genvar s=0;s<8;s++) begin : lane
        localparam int D=(s+1)%8;
        assign issue[s]=state==EXEC && issued[s]<16;
        assign target[s]=3'(D);
        assign address[s]=10'd16+issued[s];
        assign tag[s]={11'b0,stage,5'b0,3'(s),3'b0,issued[s]};
        assign accept[D]=state==EXEC;
        assign complete[s]=retired[s]==16;
        assign rx_fire[s]=resp[D] && accept[D];
        assign rx_error[s]=rx_fire[s] && (origin[D]!=3'(s) || retired[s]>=issued[s] ||
                           returned[D]!={11'b0,stage,5'b0,3'(s),3'b0,retired[s]});
        // Each stream's ordered response at the next physical chip is
        // written back only on a handshake. No payload reset is needed.
        always_ff @(posedge clk) begin
            if(in_valid_i && in_ready_o && stream_id==s)
                bank[s][input_index][row_id]<=in_data_i;
            else if(post_valid && post_accept && stream_id==s)
                bank[s][write_bank][row_id]<=pdata;
            else if(resp[D] && accept[D] && retired[s]<16)
                bank[s][write_bank][retired[s][3:0]]<=result[D];
        end
    end
    groq_matvec_cluster engine(.clk(clk),.rst_n(rst_n),.start_i(state==START),
        .rearm_i(state==DRAIN),.rearm_ready_o(can_rearm),.dma_chip_i(stream_id),
        .dma_desc_valid_i(state==DESC),.dma_data_valid_i(state==PAYLOAD),
        .dma_desc_i(desc),.dma_data_i(dma_word),.dma_parity_i(parity),
        .dma_desc_ready_o(desc_ready),.dma_data_ready_o(data_ready),.dma_done_o(dma_done),
        .link_delay_i(8'h96),.inject_crc_i('0),.req_valid_i(issue),.req_ready_o(grant),
        .req_dst_i(target),.req_row_i(address),.req_tag_i(tag),
        .rsp_valid_o(resp),.rsp_ready_i(accept),.rsp_src_o(origin),
        .rsp_tag_o(returned),.rsp_data_o(result),.commit_o(commit),
        .crc_o(),.issue_slot_o(),.fatal_o(failed));
    always_ff @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            state<=LOAD; stream_id<=0; input_index<=0; row_id<=0;
            stage<=7; beat<=0; issued<='0; retired<='0; bad<=0;
        end else if(!fatal_o) begin
            if(state!=EXEC && |resp) bad<=1;
            case(state)
                LOAD: if(in_valid_i) begin
                    row_id<=row_id+1'b1;
                    if(row_id==15) begin
                        input_index<=input_index+1'b1;
                        if(input_index==6) begin
                            input_index<=0; stream_id<=stream_id+1'b1;
                            if(stream_id==7) state<=SELECT_OP;
                        end
                    end
                end
                SELECT_OP: state<=matrix ? DESC : POST_SEND;
                POST_SEND: if(post_ready) state<=POST_WAIT;
                POST_WAIT: if(post_valid && post_accept) begin
                    state<=POST_SEND;
                    row_id<=row_id+1'b1;
                    if(row_id==15) begin
                        stream_id<=stream_id+1'b1;
                        if(stream_id==7) state<=ADVANCE;
                    end
                end
                DESC: if(desc_ready) state<=PAYLOAD;
                PAYLOAD: if(data_ready) begin
                    beat<=beat+1'b1;
                    if(beat==31) state<=DMA_END;
                end
                DMA_END: if(dma_done) begin
                    stream_id<=stream_id+1'b1;
                    state<=stream_id==7 ? START : DESC;
                end
                START: begin issued<='0;retired<='0;state<=EXEC;end
                EXEC: begin
                    if(|rx_error) bad<=1;
                    for(int s=0;s<8;s++) begin
                        if(issue[s] && grant[s]) issued[s]<=issued[s]+1'b1;
                        if(rx_fire[s]) retired[s]<=retired[s]+1'b1;
                    end
                    if(&complete) state<=DRAIN;
                end
                DRAIN: if(can_rearm) state<=ADVANCE;
                ADVANCE: begin
                    stage<=stage==20 ? 5'd7 : stage+1'b1;
                    state<=stage==20 ? LOAD : SELECT_OP;
                end
                default: bad<=1;
            endcase
        end
    end
endmodule
