// Lossless 64x512 tied-head reduction from eight independent MEM_E ports.
// Chips 0..3 and 4..7 each compute four K=16 shards of 16 output lanes.
// Destination (source+1)%8. Host issues 3 planes per row, rows per tile,
// 16 tiles per batch. A pair of 16-lane results retires atomically.
// The three bytes suffice because |dot16| <= 262144. Output logits
// have one common scale within a row. Equal scores prefer lower IDs.
module groq_head_reduce #(parameter int ROWS=16, parameter bit DYNAMIC=0, parameter bit P_PIPE_ARGMAX=1'b0) (
    input logic clk, rst_n,
    input logic [7:0] valid_i,
    output logic [7:0] ready_o,
    input logic [7:0][2:0] src_i,
    input logic [7:0][31:0] tag_i,
    input logic [7:0][127:0] data_i,
    output logic valid_o,
    input logic ready_i,
    output logic [3:0] tile_o,
    output logic [6:0] row_o,
    output logic [31:0][31:0] logits_o,
    output logic [8:0] top1_o,
    output logic fault_o,
    input logic single_i
);
`ifndef SYNTHESIS
    if (ROWS<1 || ROWS>128) begin : gen_invalid_rows
        initial $fatal(1,"unsupported head batch");
    end
`endif
    logic [1:0] plane;
    logic [7:0][127:0] low, middle;
    localparam int ROW_W   = (ROWS > 1) ? $clog2(ROWS) : 1;
    localparam int ROW_CAP = 1 << ROW_W;
    // Exact 26-bit signed arithmetic: sum of four 24-bit signed shards fits in [-2^25, 2^25-4].
    logic signed [25:0] best[ROW_CAP];
    logic [8:0] id[ROW_CAP];
    logic mismatch;
    logic [3:0] stg_tile_q;
    logic [6:0] stg_row_q;
    wire [31:0] expected_tag={19'd0,stg_tile_q,stg_row_q,plane};
    always_comb begin
        mismatch=0;
        for(int s=0;s<8;s++)
            if(valid_i[(s+1)%8] && (src_i[(s+1)%8]!=s[2:0] || tag_i[(s+1)%8]!=expected_tag))
                mismatch=1;
    end
    wire complete=(&valid_i) && !fault_o && !mismatch;
    logic signed [25:0] sum26[32];
    for(genvar i=0;i<32;i++) begin : lane
        logic signed [25:0] partial[4];
        for(genvar k=0;k<4;k++) begin : shard
            localparam int D=(4*(i/16)+1+k)%8, B=8*(i%16);
            wire signed [23:0] raw=$signed({data_i[D][B+:8],middle[D][B+:8],low[D][B+:8]});
            assign partial[k]=$signed({{2{raw[23]}},raw});
        end
        assign sum26[i]=(partial[0]+partial[1])+(partial[2]+partial[3]);
    end

    // The plane counter discards an incomplete tuple on reset. Data
    // needs only the same clock enable in both reducer configurations.
    always_ff @(posedge clk) if (&ready_o) begin
        if (plane==0) low<=data_i;
        if (plane==1) middle<=data_i;
    end

    if (!P_PIPE_ARGMAX) begin : gen_comb_argmax
        wire [ROW_W-1:0] row_idx = (ROWS == 1) ? '0 : stg_row_q[ROW_W-1:0];
        logic signed [25:0] next_best;
        assign tile_o  = stg_tile_q;
        assign row_o   = stg_row_q;
        assign valid_o = complete && plane==2;
        assign ready_o = {8{complete && (plane!=2 || ready_i)}};
        for(genvar i=0;i<32;i++) begin : out_logit
            assign logits_o[i]={{6{sum26[i][25]}},sum26[i]};
        end
        // Pairwise max tree, with the older candidate on the left.
        logic signed [25:0] score0[0:31];
        logic [4:0] column0[0:31];
        for(genvar j=0;j<32;j++) begin : level0
            assign score0[j]=sum26[j];
            assign column0[j]=$unsigned(5'(j));
        end
        logic signed [25:0] score1[0:15];
        logic [4:0] column1[0:15];
        for(genvar j=0;j<16;j++) begin : level1
            wire left_wins=score0[2*j]>=score0[2*j+1];
            assign score1[j]=left_wins ? score0[2*j] : score0[2*j+1];
            assign column1[j]=left_wins ? column0[2*j] : column0[2*j+1];
        end
        logic signed [25:0] score2[0:7];
        logic [4:0] column2[0:7];
        for(genvar j=0;j<8;j++) begin : level2
            wire left_wins=score1[2*j]>=score1[2*j+1];
            assign score2[j]=left_wins ? score1[2*j] : score1[2*j+1];
            assign column2[j]=left_wins ? column1[2*j] : column1[2*j+1];
        end
        logic signed [25:0] score3[0:3];
        logic [4:0] column3[0:3];
        for(genvar j=0;j<4;j++) begin : level3
            wire left_wins=score2[2*j]>=score2[2*j+1];
            assign score3[j]=left_wins ? score2[2*j] : score2[2*j+1];
            assign column3[j]=left_wins ? column2[2*j] : column2[2*j+1];
        end
        logic signed [25:0] score4[0:1];
        logic [4:0] column4[0:1];
        for(genvar j=0;j<2;j++) begin : level4
            wire left_wins=score3[2*j]>=score3[2*j+1];
            assign score4[j]=left_wins ? score3[2*j] : score3[2*j+1];
            assign column4[j]=left_wins ? column3[2*j] : column3[2*j+1];
        end
        logic signed [25:0] score5[0:0];
        logic [4:0] column5[0:0];
        for(genvar j=0;j<1;j++) begin : level5
            wire left_wins=score4[2*j]>=score4[2*j+1];
            assign score5[j]=left_wins ? score4[2*j] : score4[2*j+1];
            assign column5[j]=left_wins ? column4[2*j] : column4[2*j+1];
        end
        always_comb begin
            next_best=score5[0];top1_o={stg_tile_q,column5[0]};
            if(stg_tile_q!=0 && best[row_idx]>=score5[0]) begin
                next_best=best[row_idx];top1_o=id[row_idx];
            end
        end
        always_ff @(posedge clk or negedge rst_n) begin
            if(!rst_n) begin stg_tile_q<=0;stg_row_q<=0;plane<=0;fault_o<=0;end
            else begin
                if(mismatch) fault_o<=1;
                if(&ready_o) begin
                    case(plane)
                        0: plane<=1;
                        1: plane<=2;
                        default:begin
                            plane<=0;
                            best[row_idx]<=next_best;
                            id[row_idx]<=top1_o;
                            if((DYNAMIC && single_i) || stg_row_q==$unsigned(7'(ROWS-1))) begin stg_row_q<=0;stg_tile_q<=stg_tile_q+1'b1;end
                            else stg_row_q<=stg_row_q+1'b1;
                        end
                    endcase
                end
            end
        end
    end else begin : gen_pipe_argmax
        // 2-Stage High-Fmax Pipelined ArgMax:
        //   Stage 1 (plane==2 accept): 4-input 26b sum26 + Level-1 32->16 pairwise compare
        //   Stage 2 (registered out) : Level-2..5 16->1 compare + cross-tile best[] update
        // Preserves full II=3 throughput with zero bubbles and exact backpressure.
        logic               p_valid_q;
        logic [3:0]         p_tile_q;
        logic [6:0]         p_row_q;
        logic signed [25:0] p_sum26_q [32];
        logic signed [25:0] p_s16_q   [16];
        logic [4:0]         p_c16_q   [16];

        wire stage2_can_accept = !p_valid_q || ready_i;
        wire stage1_fire       = complete && (plane != 2 || stage2_can_accept);
        assign ready_o = {8{stage1_fire}};
        assign valid_o = p_valid_q && !fault_o;
        assign tile_o  = p_tile_q;
        assign row_o   = p_row_q;

        for(genvar i=0;i<32;i++) begin : p_out_logit
            assign logits_o[i]={{6{p_sum26_q[i][25]}},p_sum26_q[i]};
        end

        // Stage 1: 32->16 first-level pairwise max (short combinational path after sum26)
        logic signed [25:0] stg1_s16 [16];
        logic [4:0]         stg1_c16 [16];
        for(genvar k=0;k<16;k++) begin : stg1_pair
            wire lw = sum26[2*k] >= sum26[2*k+1];
            assign stg1_s16[k] = lw ? sum26[2*k] : sum26[2*k+1];
            assign stg1_c16[k] = lw ? 5'(2*k)    : 5'(2*k+1);
        end

        // Stage 2: 16->1 4-level balanced max tree + cross-tile best comparison
        logic signed [25:0] s2_score [1:31];
        logic [4:0]         s2_col   [1:31];
        for(genvar k=0;k<16;k++) begin : s2_leaf
            assign s2_score[16+k] = p_s16_q[k];
            assign s2_col[16+k]   = p_c16_q[k];
        end
        for(genvar j=1;j<16;j++) begin : s2_pair
            wire lw = s2_score[2*j] >= s2_score[2*j+1];
            assign s2_score[j] = lw ? s2_score[2*j] : s2_score[2*j+1];
            assign s2_col[j]   = lw ? s2_col[2*j]   : s2_col[2*j+1];
        end

        wire [ROW_W-1:0] p_row_idx = (ROWS == 1) ? '0 : p_row_q[ROW_W-1:0];
        logic signed [25:0] p_next_best;
        always_comb begin
            p_next_best = s2_score[1];
            top1_o      = {p_tile_q, s2_col[1]};
            if (p_tile_q != 0 && best[p_row_idx] >= s2_score[1]) begin
                p_next_best = best[p_row_idx];
                top1_o      = id[p_row_idx];
            end
        end

        always_ff @(posedge clk or negedge rst_n) begin
            if(!rst_n) begin
                stg_tile_q <= 0; stg_row_q <= 0; plane <= 0; fault_o <= 0;
                p_valid_q  <= 1'b0; p_tile_q <= 0; p_row_q <= 0;
                for (int i = 0; i < 32; i++) p_sum26_q[i] <= '0;
                for (int k = 0; k < 16; k++) begin p_s16_q[k] <= '0; p_c16_q[k] <= '0; end
            end else begin
                if(mismatch) fault_o <= 1'b1;

                // Stage 2 retirement updates cross-tile best[]
                if (p_valid_q && ready_i && !fault_o) begin
                    best[p_row_idx] <= p_next_best;
                    id[p_row_idx]   <= top1_o;
                end

                if (stage1_fire && plane == 2) begin
                    p_valid_q <= 1'b1;
                    p_tile_q  <= stg_tile_q;
                    p_row_q   <= stg_row_q;
                    for (int i = 0; i < 32; i++) p_sum26_q[i] <= sum26[i];
                    for (int k = 0; k < 16; k++) begin
                        p_s16_q[k] <= stg1_s16[k];
                        p_c16_q[k] <= stg1_c16[k];
                    end
                end else if (ready_i) begin
                    p_valid_q <= 1'b0;
                end

                if (stage1_fire) begin
                    case(plane)
                        0: plane <= 1;
                        1: plane <= 2;
                        default: begin
                            plane <= 0;
                            if((DYNAMIC && single_i) || stg_row_q==$unsigned(7'(ROWS-1))) begin stg_row_q<=0;stg_tile_q<=stg_tile_q+1'b1;end
                            else stg_row_q<=stg_row_q+1'b1;
                        end
                    endcase
                end
            end
        end
    end
endmodule
