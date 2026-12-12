// Two independently advancing KV contexts, one shared eight-chip array.
// A cohort is frozen on admission and can contain either or both users.
module groq_decode_batch(
    input logic clk,rst_n,load_i,stress_crc_i,
    input logic [14:0] address_i,
    input logic [127:0] image_i,
    input logic [1:0] request_i,restart_i,feedback_i,
    input logic [1:0][8:0] token_i,
    output logic [1:0] grant_o,
    output logic valid_o,owner_o,error_o,
    input logic ready_i,
    output logic [8:0] position_o,best_o,
    output logic [3:0] block_o,
    output logic [31:0][31:0] logits_o,
    output logic [7:0] fire_o,commit_o,crc_o
);
    typedef enum logic [2:0] {WAIT_TILE,FILL,START,RUN,DRAIN} phase_t;
    phase_t phase;
    logic [1:0] cohort,req,active,valid,take,broken,returned;
    logic [1:0][7:0] index;
    logic [1:0][3:0][127:0] act;
    logic [1:0][8:0] pos,best;
    logic [1:0][3:0] block_id;
    logic [1:0][31:0][31:0] logits;
    logic [31:0][31:0] dots;
    logic [7:0] tile;
    logic [4:0] beat;
    logic [3:0] serial,reduced;
    logic [2:0] tx;
    logic [11:0] flips;
    logic error,mac_fault,sum_fault,turn;
    logic [7:0] transfer,grant,response,accept;
    logic [7:0][127:0] words,data;
    logic [7:0][2:0] dst,source;
    logic [7:0][9:0] row;
    logic [7:0][31:0] tag,ret_tag;
    logic [6:0] result_row;
    wire fill_ready,can_rearm,reduce_valid;
    wire pair=&cohort;
    wire selected=cohort[0]?0:1;
    wire result_owner=pair ? result_row[0] : selected;
    wire complete=phase==DRAIN && can_rearm;
    wire [1:0] offers=active==0 && !error_o ? request_i : 0;
    wire [2:0] count=pair ? 6 : 3;
    assign error_o=error || mac_fault || sum_fault || |broken;
    assign valid_o=|valid && !error_o;
    assign owner_o=valid[turn] ? turn : ~turn;
    assign take=valid_o && ready_i ? (2'b01<<owner_o):0;
    assign block_o=block_id[owner_o];
    assign logits_o=logits[owner_o];
    assign position_o=pos[owner_o];
    assign best_o=best[owner_o];
    assign transfer={8{phase==RUN && tx<count}};
    assign fire_o=transfer & grant;
    for(genvar s=0;s<2;s++) begin : lane
        wire [1:0] got;
        assign grant_o[s]=got[0];
        groq_story_decode #(.EXTERNAL(1)) decoder(
            .clk(clk),.rst_n(rst_n),.load_i(load_i && active==0),
            .address_i(address_i),.image_i(image_i),.request_i({1'b0,offers[s]}),
            .restart_i({1'b0,restart_i[s]}),.feedback_i({1'b0,feedback_i[s]}),
            .token_i({9'd0,token_i[s]}),.grant_o(got),.ready_i(take[s]),.valid_o(valid[s]),
            .owner_o(),.position_o(pos[s]),.best_o(best[s]),.logits_o(logits[s]),
            .block_o(block_id[s]),.error_o(broken[s]),.stage_o(),.layer_o(),
            .fire_o(),.commit_o(),.crc_o(),.tile_request_o(req[s]),.tile_index_o(index[s]),
            .activation_o(act[s]),.tile_data_i(dots),.tile_done_i(complete && cohort[s]),
            .tile_valid_i(reduce_valid && result_owner==s));
    end
    // One resident copy per shard. Write the 131 tiles through the image
    // port once. Refill all eight MEM_W instances in parallel before issue.
    wire [14:0] offset=address_i>=17245 ? address_i-17245 : address_i%3449;
    wire [7:0] load_tile=address_i>=17245 ? 115+offset/128 : (address_i/3449)*23+offset/128;
    wire store=load_i && !active && address_i<19293 && offset<2944;
    wire act_owner=(pair && beat==17) || selected;
    for(genvar s=0;s<8;s++) begin : bank
        logic [127:0] weights[0:2095];
        always_ff @(posedge clk) if(store && offset[6:4]==s)
            weights[{load_tile,offset[3:0]}]<=image_i;
        assign words[s]=beat<16 ? weights[{tile,beat[3:0]}] : act[act_owner][s%4];
        assign dst[s]=3'((s+1)%8);
        assign row[s]=16+tx/3;
        assign tag[s]={19'd0,serial,7'(tx/3),2'(tx%3)};
    end
    groq_matvec_cluster #(.ACC_BYTES(1),.LOCAL_FILL(1)) engine(
        .clk(clk),.rst_n(rst_n),.start_i(phase==START),.rearm_i(phase==DRAIN),
        .rearm_ready_o(can_rearm),.dma_chip_i('0),.dma_desc_valid_i(1'b0),
        .dma_data_valid_i(1'b0),.dma_desc_i('0),.dma_data_i('0),.dma_parity_i('0),
        .dma_desc_ready_o(),.dma_data_ready_o(),.dma_done_o(),
        .local_write_i(phase==FILL),.local_ready_o(fill_ready),.local_row_i(beat),.local_data_i(words),
        .link_delay_i('0),.inject_crc_i({8{flips[11]}}),.req_valid_i(transfer),
        .req_ready_o(grant),.req_dst_i(dst),.req_row_i(row),.req_tag_i(tag),
        .rsp_valid_o(response),.rsp_ready_i(accept),.rsp_src_o(source),
        .rsp_tag_o(ret_tag),.rsp_data_o(data),.commit_o(commit_o),.crc_o(crc_o),
        .issue_slot_o(),.fatal_o(mac_fault));
    groq_head_reduce #(.ROWS(2),.DYNAMIC(1)) gather(
        .clk(clk),.rst_n(rst_n),.valid_i(response),.ready_o(accept),.src_i(source),
        .tag_i(ret_tag),.data_i(data),.single_i(!pair),.valid_o(reduce_valid),
        .ready_i(1'b1),.tile_o(reduced),.row_o(result_row),.logits_o(dots),
        .top1_o(),.fault_o(sum_fault));
    always_ff @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            phase<=WAIT_TILE;turn<=0;active<=0;cohort<=0;serial<=0;
            error<=0;tx<=0;beat<=0;flips<=0;tile<=0;returned<=0;
        end else begin
            flips<={flips[10:0],(stress_crc_i && &fire_o && tx==1)};
            if(load_i && active!=0) error<=1;
            if(|grant_o) begin active<=grant_o;cohort<=grant_o;end
            if(|take) begin
                turn<=~owner_o;
                if(block_o==15) active<=active & ~take;
            end
            if((|fire_o && !(&fire_o)) || (|response && phase!=RUN)) error<=1;
            case(phase)
                WAIT_TILE:if(|active && (req & cohort)==cohort) begin
                    if(pair && index[0]!=index[1]) error<=1;
                    tile<=index[selected];beat<=0;phase<=FILL;
                end
                FILL:if(fill_ready) begin
                    if(beat==(pair?17:16)) phase<=START;
                    else beat<=beat+1'b1;
                end
                START:begin tx<=0;returned<=0;phase<=RUN;end
                RUN:begin
                    if(&fire_o) tx<=tx+1'b1;
                    if(reduce_valid) begin
                        if(reduced!=serial || returned[result_owner] || !cohort[result_owner]) error<=1;
                        returned[result_owner]<=1;
                        if(result_row==(pair?1:0)) begin
                            if(tx!=count) error<=1;
                            phase<=DRAIN;
                        end
                    end
                end
                DRAIN:if(can_rearm) begin
                    if(returned!=cohort) error<=1;
                    phase<=WAIT_TILE;serial<=serial+1'b1;
                end
                default:error<=1;
            endcase
        end
    end
endmodule
