module groq_decode_pool #(parameter int N=16, W=(N>1 ? $clog2(N) : 1), parameter bit ROLLING=0, EARLY_ISSUE=0, DENSE=0, TAIL_LOAD=0, SINGLE_PASS=0, FAST_II1=0, ACT_REUSE=0, parameter int KV_UNROLL=1, parameter bit WEST_EJECT=0, FAST_LAUNCH=0, LOOKAHEAD2=0)(
    input logic clk,rst_n,load_i,stress_crc_i,
    input logic [14:0] address_i,
    input logic [127:0] image_i,
    input logic [N-1:0] request_i,restart_i,feedback_i,
    input logic [N-1:0][8:0] token_i,
    output logic [N-1:0] grant_o,
    output logic valid_o,error_o,
    output logic [W-1:0] owner_o,
    input logic ready_i,
    output logic [8:0] position_o,best_o,
    output logic [3:0] block_o,
    output logic [31:0][31:0] logits_o,
    output logic [7:0] fire_o,commit_o,crc_o
);
    typedef enum logic [2:0] {WAIT_TILE,PRIME,FILL,START,RUN,DRAIN} phase_t;
    phase_t phase;
    logic [N-1:0] cohort,req,active,valid,take,broken,returned;
    logic [N-1:0][7:0] index;
    logic [N-1:0][3:0][127:0] act;
    logic [N-1:0][8:0] pos,best;
    logic [N-1:0][3:0] block_id;
    logic [N-1:0][31:0][31:0] logits;
    logic [31:0][31:0] dots;
    logic [7:0] tile;
    logic [6:0] beat;
    logic [3:0] serial,reduced;
    logic [7:0] tx;
    logic [11:0] flips;
    logic error,mac_fault,sum_fault;
    logic [W-1:0] turn;
    logic [N-1:0][W-1:0] users;
    logic [W:0] size;
    localparam bit USE_ACT_BANK = (N > 16) || SINGLE_PASS || FAST_II1 || ACT_REUSE;
    if(N!=1 && N!=2 && N!=4 && N!=8 && N!=16 && N!=32 && N!=64) initial $fatal(1,"unsupported pool");
    function automatic bit needs_act_fill(input logic [7:0] t);
        logic [4:0] lt;
        if (t >= 8'd115) return (t == 8'd115);
        lt = 5'(t % 8'd23);
        return (lt == 5'd0 || lt == 5'd4 || lt == 5'd6 || lt == 5'd17 || lt == 5'd19 || lt == 5'd21);
    endfunction
    // Compact arbitrary, possibly sparse grants into consecutive MEM_W rows.
    always_comb begin
        size=0;users='0;
        for(int j=0;j<N;j++) if(cohort[j]) begin
            users[size[W-1:0]]=W'(j);
            size=size+1'b1;
        end
        owner_o=turn;
        for(int j=N-1;j>=0;j--) if(valid[W'(turn+j)]) owner_o=W'(turn+j);
    end
    logic [7:0] transfer,grant,response,accept;
    logic [7:0][127:0] words,data;
    logic [7:0][2:0] dst,source;
    logic [7:0][9:0] row;
    logic [7:0][31:0] tag,ret_tag;
    logic [6:0] result_row;
    wire complete,fill_ready,can_rearm,reduce_valid;
    wire [W-1:0] result_owner=users[result_row[W-1:0]];
    wire [W-1:0] selected=users[0];
    wire last_row=result_row+1==size;
    // Idle lanes may work on the following token while the tile
    // schedule is frozen for the current cohort. Never reload weights
    // until the last result and all queued grants have drained.
    logic [N-1:0] draining;
    wire [N-1:0] offers=error_o || load_i ? '0 :
        ROLLING ? (request_i & ~active) : (active==0 ? request_i : '0);
    wire [N-1:0] retired_mask=block_o==15 && valid_o && ready_i ? take : '0;
    wire [N-1:0] next_active=(active & ~retired_mask) | grant_o;
    wire [N-1:0] survivors=draining & ~retired_mask;
    wire launch_batch=ROLLING ? (cohort==0 && draining==0 && |next_active) : |grant_o;
    wire [7:0] count=8'(size)*8'd3;
    assign error_o=error || mac_fault || sum_fault || |broken;
    assign valid_o=|valid && !error_o;
    assign take=valid_o && ready_i ? (N'(1)<<owner_o):0;
    assign block_o=block_id[owner_o];
    assign logits_o=logits[owner_o];
    assign position_o=pos[owner_o];
    assign best_o=best[owner_o];
    assign transfer={8{phase==RUN && tx<count}};
    assign fire_o=transfer & grant;
    for(genvar s=0;s<N;s++) begin : lane
        wire [1:0] got;
        assign grant_o[s]=got[0];
        groq_story_decode #(.EXTERNAL(1),.KV_UNROLL(KV_UNROLL),.FAST_LAUNCH(FAST_LAUNCH)) decoder(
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
    // Prime tile zero, then read tile k+1 while k is executing.
    // MEM_W pages 0..15 and 32..47 alternate, 16..31 hold activations.
    logic fetching,pending;
    logic [4:0] issued;
    logic [3:0] staged;
    logic [7:0] target, loaded_tile;
    wire [7:0][127:0] resident;
    wire read_en=fetching && issued<16 && (!pending || fill_ready);
    assign complete=phase==DRAIN && !fetching && !pending && can_rearm;
    wire [5:0] local_row=pending ? (LOOKAHEAD2 ? {2'b00,staged} : {target[0],1'b0,staged}) : beat[5:0];
    wire [1:0] local_bank=pending ? (LOOKAHEAD2 ? (target[0] ? 2'd2 : 2'd0) : 2'd0) : (USE_ACT_BANK ? 2'd1 : 2'd0);
    wire push=pending || phase==FILL;
    wire [W-1:0] act_owner=users[beat[W-1:0]];
    wire [14:0] offset=address_i>=17245 ? address_i-17245 : address_i%3449;
    wire [7:0] load_tile=address_i>=17245 ? 115+offset/128 : (address_i/3449)*23+offset/128;
    wire store=load_i && !active && address_i<19293 && offset<2944;
    groq_weight_store weights(.clk(clk),.write_i(store),.read_i(read_en),
        .tile_i(store ? load_tile : target),.row_i(store ? offset[3:0] : issued[3:0]),
        .shard_i(offset[6:4]),.data_i(image_i),.data_o(resident));
    for(genvar s=0;s<8;s++) begin : bank
        assign words[s]=pending ? resident[s] : act[act_owner][s%4];
        assign dst[s]=3'((s+1)%8);
        assign row[s]=USE_ACT_BANK ? 10'(tx/3) : 10'(16+tx/3);
        assign tag[s]={19'd0,serial,7'(tx/3),2'(tx%3)};
    end
    // Once the inactive page is complete, use the retirement tail of
    // the last plane to stream the next 16 rows into the eight MXMs.
    // Do not change cohort ownership until the old tile actually drains.
    logic launched;
    wire next_tile_loaded = LOOKAHEAD2 ? (loaded_tile != 8'hFF && loaded_tile >= tile + 8'd1) : !fetching;
    wire tail_load=TAIL_LOAD && DENSE && EARLY_ISSUE && phase==RUN &&
                   tile<130 && next_tile_loaded && !launched && tx==count;
    always_ff @(posedge clk or negedge rst_n)
        if(!rst_n) launched<=0;
        else if(phase==START) launched<=0;
        else if(tail_load) launched<=1;
    groq_matvec_cluster #(.ACC_BYTES(1),.LOCAL_FILL(1),.PING(1),.EARLY_ISSUE(EARLY_ISSUE),.DENSE(DENSE),.TAIL_LOAD(TAIL_LOAD),.SINGLE_PASS(SINGLE_PASS),.FAST_II1(FAST_II1),.ACT_BANK(USE_ACT_BANK),.WEST_EJECT(WEST_EJECT),.SPLIT_WT_BANK(LOOKAHEAD2)) engine(
        .tail_load_i(tail_load),
        .clk(clk),.rst_n(rst_n),.start_i(phase==START),.rearm_i(phase==DRAIN && !fetching),.ping_i(tile[0]),
        .rearm_ready_o(can_rearm),.dma_chip_i('0),.dma_desc_valid_i(1'b0),
        .dma_data_valid_i(1'b0),.dma_desc_i('0),.dma_data_i('0),.dma_parity_i('0),
        .dma_desc_ready_o(),.dma_data_ready_o(),.dma_done_o(),
        .local_write_i(push),.local_ready_o(fill_ready),.local_row_i(local_row),.local_data_i(words),.local_bank_i(local_bank),
        .link_delay_i('0),.inject_crc_i({8{flips[11]}}),.req_valid_i(transfer),
        .req_ready_o(grant),.req_dst_i(dst),.req_row_i(row),.req_tag_i(tag),
        .rsp_valid_o(response),.rsp_ready_i(accept),.rsp_src_o(source),
        .rsp_tag_o(ret_tag),.rsp_data_o(data),.commit_o(commit_o),.crc_o(crc_o),
        .issue_slot_o(),.fatal_o(mac_fault));
    groq_head_reduce #(.ROWS(N),.DYNAMIC(1)) gather(
        .clk(clk),.rst_n(rst_n),.valid_i(response),.ready_o(accept),.src_i(source),
        .tag_i(ret_tag),.data_i(data),.single_i(last_row),.valid_o(reduce_valid),
        .ready_i(1'b1),.tile_o(reduced),.row_o(result_row),.logits_o(dots),
        .top1_o(),.fault_o(sum_fault));
    always_ff @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            phase<=WAIT_TILE;turn<=0;active<=0;cohort<=0;draining<=0;serial<=0;
            fetching<=0;pending<=0;issued<=0;staged<=0;target<=0;loaded_tile<=8'hFF;
            error<=0;tx<=0;beat<=0;flips<=0;tile<=0;returned<=0;
        end else begin
            flips<={flips[10:0],(stress_crc_i && &fire_o && tx==1)};
            if(load_i && active!=0) error<=1;
            active<=next_active;
            if (launch_batch) cohort<=next_active;
            if (ROLLING) begin
                draining<=survivors;
                if (complete && tile==130) begin
                    draining<=cohort;
                    cohort<=0;
                end
            end
            if(|take) turn<=owner_o+1'b1;
            if((|fire_o && !(&fire_o)) || (|response && phase!=RUN)) error<=1;
            if(read_en) begin issued<=issued+1'b1;pending<=1;staged<=issued[3:0];end
            else if(pending && fill_ready) pending<=0;
            if(pending && fill_ready && staged==15) begin fetching<=0; loaded_tile<=target; end
            case(phase)
                WAIT_TILE:if(|active && |cohort && (req & cohort)==cohort) begin
                    for(int j=0;j<N;j++) if(cohort[j] && index[j]!=index[selected]) error<=1;
                    tile<=index[selected];beat<=USE_ACT_BANK ? 7'd0 : 7'd16;
                    if(index[selected]==0) begin
                        target<=0;loaded_tile<=8'hFF;issued<=0;fetching<=1;phase<=PRIME;
                    end else begin
                        if(LOOKAHEAD2 ? (loaded_tile==8'hFF || loaded_tile<index[selected]) : (index[selected]!=target)) error<=1;
                        phase<=(ACT_REUSE && !needs_act_fill(index[selected])) ? START : FILL;
                    end
                end
                PRIME:if(!fetching && !pending) phase<=FILL;
                FILL:if(fill_ready) begin
                    if(USE_ACT_BANK ? (beat+7'd1==7'(size)) : (beat==7'd15+7'(size))) phase<=START;
                    else beat<=beat+1'b1;
                end
                START:begin
                    tx<=0;returned<=0;phase<=RUN;
                    // In LOOKAHEAD2 mode, prefetch Tile 1 into Bank 2 during Tile 0's 18-cycle warm-up!
                    if(LOOKAHEAD2 && tile==0 && !fetching && loaded_tile==8'd0) begin
                        target<=8'd1;issued<=0;fetching<=1;
                    end
                end
                RUN:begin
                    if(&fire_o) begin
                        tx<=tx+1'b1;
                        if(LOOKAHEAD2) begin
                            if(tx==0 && tile<129 && !fetching) begin
                                target<=tile+8'd2;issued<=0;fetching<=1;
                            end
                        end else if(tx==0 && tile<130) begin
                            target<=tile+1'b1;issued<=0;fetching<=1;
                        end
                    end
                    if(reduce_valid) begin
                        if(reduced!=serial || returned[result_owner] || !cohort[result_owner]) error<=1;
                        returned[result_owner]<=1;
                        if(last_row) begin
                            if(tx!=count) error<=1;
                            phase<=DRAIN;
                        end
                    end
                end
                DRAIN:if(complete) begin
                    if(returned!=cohort) error<=1;
                    phase<=WAIT_TILE;serial<=serial+1'b1;
                end
                default:error<=1;
            endcase
        end
    end
endmodule
