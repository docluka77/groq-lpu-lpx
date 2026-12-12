// Stories260K, one 16-token causal prefill through a programmable layer.
// Weights and tables arrive over cfg during idle. Layer 0 looks up token
// embeddings. Later layers keep the preceding residual entirely on chip.
// All linear layers go through groq_linear32. Q12 residuals, Q24 weight
// scales, Q15 rotary coefficients and Q16 activation tables.
module groq_story_layer(
    input logic clk,rst_n,cfg_valid_i,
    input logic [13:0] cfg_addr_i,
    input logic [127:0] cfg_data_i,
    input logic start_i,continue_i,inject_i,
    // Issue head_i together with continue_i after the final layer.
    // feedback_i starts a fresh prefill from the saved token history.
    input logic head_i,feedback_i,
    input logic [3:0] append_pos_i,
    output logic [3:0] vocab_block_o,
    output logic [8:0] best_o,
    input logic [15:0][8:0] tokens_i,
    output logic idle_o,valid_o,error_o,
    input logic ready_i,
    output logic [3:0] token_o,word_o,stage_o,
    output logic [127:0] data_o,
    output logic [7:0] issue_o,commit_o,crc_o
);
    typedef logic signed [31:0] fx;
    typedef logic signed [63:0] wide;
    typedef enum logic [3:0] {IDLE,EMBED,NORM,QUANT,LAUNCH,LINEAR,ROTARY,ATTN,
                    RESIDUAL,ACT,OUTPUT_WORD} state_t;
    state_t state;
    logic [127:0] cfg[0:12287];
    fx x[16][64],a[16][192],qkv[16][128],ff[16][352],down[16][64],peak[16];
    logic signed [7:0] packed_a[16][192];
    logic [8:0] tokens[16],winner[16];
    logic lm,have_predictions;
    fx top_score[16],next_score;
    logic [4:0] tile;
    assign vocab_block_o=tile[3:0];
    logic [3:0] r;
    logic [2:0] head,chip;
    logic [4:0] beat;
    logic [6:0] dstrow;
    logic [31:0][31:0] dots;
    logic err,broken,complete,returning,corrupt,have_hidden;
    wire [127:0] dma_word;
    wire [1:0] chunk=tile<17 ? 0 : (tile-17)/2;
    wire [3:0] bank=4'(chunk*4+chip[1:0]);
    wire [127:0] activation;
    for(genvar j=0;j<16;j++) begin : pack_lane
        assign activation[8*j+:8]=packed_a[beat[3:0]][bank*16+j];
    end
    assign dma_word=beat[4] ? activation : cfg[tile*128+chip*16+beat[3:0]];
    assign idle_o=rst_n && state==IDLE && !error_o;
    assign valid_o=state==OUTPUT_WORD && !error_o;
    assign error_o=err || broken;
    assign token_o=r;
    for(genvar k=0;k<4;k++) begin : out_lane
        assign data_o[32*k+:32]=lm ? down[r][word_o*4+k] : x[r][word_o*4+k];
    end
    // All logits in a row share the same positive scale. Advance
    // the greedy reduction on exactly the output transfer edge.
    always_comb begin
        next_score=top_score[r];best_o=winner[r];
        for(int j=0;j<4;j++) begin
            if((tile==0 && word_o==0 && j==0) || fx'(data_o[32*j+:32])>next_score) begin
                next_score=fx'(data_o[32*j+:32]);
                best_o={tile[3:0],word_o[2:0],2'(j)};
            end
        end
    end
    groq_linear32 mac(.clk(clk),.rst_n(rst_n),.go_i(state==LAUNCH),.inject_i(corrupt),
        .chip_o(chip),.beat_o(beat),.word_i(dma_word),.valid_o(returning),.done_o(complete),
        .bad_o(broken),.row_o(dstrow),.dots_o(dots),.fired_o(issue_o),.commit_o(commit_o),.crc_o(crc_o));
    function automatic fx param32(input int base,index);
        return cfg[base+index/4][(index%4)*32+:32];
    endfunction
    function automatic wide divround(input wide v,input wide d);
        return v<0 ? -((-v+d/2)/d) : (v+d/2)/d;
    endfunction
    function automatic wide root(input wide v);
        wide m,b;
        m=0;
        for(int i=30;i>=0;i--) begin
            b=m|(64'sd1<<i);
            if(b*b<=v) m=b;
        end
        return m;
    endfunction
    function automatic wide dot8(input int pos,h,prev);
        wide v;
        v=0;
        for(int k=0;k<8;k++)
            v=v+wide'(qkv[pos][8*h+k])*wide'(qkv[prev][64+8*(h/2)+k]);
        return v;
    endfunction
    function automatic fx dequant(input fx sum,input fx mx,input fx scale);
        return fx'(divround(wide'(sum)*wide'(mx)*wide'(scale),64'sd2130706432));
    endfunction
    always_ff @(posedge clk) if(cfg_valid_i && idle_o && cfg_addr_i<12288) cfg[cfg_addr_i]<=cfg_data_i;
    always_ff @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            state<=IDLE;tile<=0;r<=0;word_o<=0;stage_o<=0;head<=0;err<=0;corrupt<=0;have_hidden<=0;lm<=0;have_predictions<=0;
        end else if(!error_o) begin
            stage_o<=0;
            if((cfg_valid_i && (!idle_o || cfg_addr_i>=12288)) ||
               (start_i && (!idle_o || cfg_valid_i || (continue_i && !have_hidden)))) err<=1;
            case(state)
                IDLE: if(start_i) begin
                    lm<=head_i;
                    if((head_i && !continue_i) ||
                       (feedback_i && (continue_i || !have_predictions || append_pos_i==0))) err<=1;
                    if(!continue_i) begin
                        have_predictions<=0;
                        have_hidden<=0;
                        if(feedback_i) tokens[append_pos_i]<=winner[append_pos_i-1'b1];
                        else for(int i=0;i<16;i++) tokens[i]<=tokens_i[i];
                    end
                    tile<=0;r<=0;corrupt<=inject_i;
                    state<=continue_i ? NORM : EMBED;
                end
                EMBED: begin
                    for(int i=0;i<64;i++) x[r][i]<=param32(4096,tokens[r]*64+i);
                    r<=r+1'b1;
                    if(r==15) state<=NORM;
                end
                NORM: begin
                    wide ss,divisor;
                    ss=0;
                    for(int i=0;i<64;i++) ss=ss+wide'(x[r][i])*wide'(x[r][i]);
                    divisor=root((ss>>>6)+168);
                    for(int i=0;i<64;i++)
                        a[r][i]<=fx'(divround(wide'(x[r][i])*wide'(param32(tile==0 ? 3128:3144,i)),divisor));
                    r<=r+1'b1;
                    if(r==15) begin stage_o<=lm ? 10 : tile==0?1:6;state<=QUANT;end
                end
                QUANT: begin
                    wide mx,v;
                    mx=1;
                    for(int i=0;i<172;i++) if(i<64 || tile==17) begin
                        v=wide'(a[r][i]);if(v<0) v=-v;
                        if(v>mx) mx=v;
                    end
                    peak[r]<=fx'(mx);
                    for(int i=0;i<192;i++) begin
                        if(i<64 || (tile==17 && i<172)) packed_a[r][i]<=8'(divround(wide'(a[r][i])*127,mx));
                        else packed_a[r][i]<=0;
                    end
                    r<=r+1'b1;
                    if(r==15) state<=LAUNCH;
                end
                LAUNCH:state<=LINEAR;
                LINEAR:begin
                    if(returning) begin
                        for(int j=0;j<32;j++) begin
                            int col;
                            fx raw,y;
                            col=32*((tile-17)%2)+j;
                            raw=fx'(dots[j]);
                            if(tile>=19) raw=raw+down[dstrow][col];
                            y=dequant(raw,peak[dstrow],param32(2944,32*tile+j));
                            if(lm) down[dstrow][j]<=raw;
                            else if(tile<4) qkv[dstrow][32*tile+j]<=y;
                            else if(tile<6) a[dstrow][32*(tile-4)+j]<=y;
                            else if(tile<17) ff[dstrow][32*(tile-6)+j]<=y;
                            else down[dstrow][col]<=tile<21 ? raw : y;
                        end
                    end
                    if(complete && lm) begin
                        r<=0;word_o<=0;state<=OUTPUT_WORD;
                    end else if(complete) begin
                        tile<=tile+1'b1;
                        case(tile)
                            3:begin stage_o<=2;state<=ROTARY;end
                            5:state<=RESIDUAL;
                            16:begin stage_o<=7;state<=ACT;end
                            22:state<=RESIDUAL;
                            default:state<=LAUNCH;
                        endcase
                    end
                end
                ROTARY: begin
                    for(int i=0;i<48;i++) begin
                        wide u,v,co,si;
                        u=wide'(qkv[r][2*i]);v=wide'(qkv[r][2*i+1]);
                        co=wide'(param32(3160,r*8+(i%4)*2));
                        si=wide'(param32(3160,r*8+(i%4)*2+1));
                        qkv[r][2*i]<=fx'(divround(u*co-v*si,32768));
                        qkv[r][2*i+1]<=fx'(divround(u*si+v*co,32768));
                    end
                    r<=r+1'b1;
                    if(r==15) begin state<=ATTN;head<=0;stage_o<=3;end
                end
                ATTN: begin
                    wide score[16],factor[16],best,den,num,idx;
                    best=-(64'sd1<<60);den=0;
                    for(int t=0;t<16;t++) if(t<=r) begin
                        score[t]=dot8(r,head,t);
                        if(score[t]>best) best=score[t];
                    end
                    for(int t=0;t<16;t++) if(t<=r) begin
                        idx=divround((best-score[t])*11585,64'sd17179869184);
                        factor[t]=idx>=512 ? 0 : wide'(param32(3192,int'(idx)));
                        den=den+factor[t];
                    end
                    for(int k=0;k<8;k++) begin
                        num=0;
                        for(int t=0;t<16;t++) if(t<=r)
                            num=num+factor[t]*wide'(qkv[t][96+(head/2)*8+k]);
                        a[r][head*8+k]<=fx'(divround(num,den));
                    end
                    head<=head+1'b1;
                    if(head==7) begin
                        r<=r+1'b1;
                        if(r==15) begin state<=QUANT;stage_o<=4;end
                    end
                end
                RESIDUAL:begin
                    for(int i=0;i<64;i++) x[r][i]<=x[r][i]+(tile==6 ? a[r][i]:down[r][i]);
                    r<=r+1'b1;
                    if(r==15) begin
                        stage_o<=tile==6 ? 5:9;
                        state<=tile==6 ? NORM:OUTPUT_WORD;
                        word_o<=0;
                    end
                end
                ACT:begin
                    for(int k=0;k<172;k++) begin
                        wide g,u,idx,sig;
                        g=wide'(ff[r][k]);u=wide'(ff[r][172+k]);
                        idx=divround(g,128)+256;
                        sig=idx<0 ? 0 : idx>512 ? 65536 : wide'(param32(3320,int'(idx)));
                        a[r][k]<=fx'(divround(divround(g*sig,65536)*u,4096));
                    end
                    r<=r+1'b1;
                    if(r==15) begin stage_o<=8;state<=QUANT;end
                end
                OUTPUT_WORD:if(ready_i) begin
                    if(lm) begin winner[r]<=best_o;top_score[r]<=next_score;end
                    word_o<=word_o+1'b1;
                    if(word_o==(lm ? 7:15)) begin
                        word_o<=0;r<=r+1'b1;
                        if(r==15) begin
                            if(lm && tile<15) begin tile<=tile+1'b1;state<=LAUNCH;end
                            else begin
                                state<=IDLE;
                                if(lm) have_predictions<=1;
                                else have_hidden<=1;
                            end
                        end
                    end
                end
                default:err<=1;
            endcase
        end
    end
endmodule
