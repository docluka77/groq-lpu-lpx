// Stories260K controller extension. Only the separate linear32 image goes
// into the eight LPUs. The commands here use the same packed 144-bit layout.
// cfg_space 0: parameters (128b), 1: slice image, 2: controller image.
module groq_vliw_layer (
    input logic clk,rst_n,cfg_valid_i,
    input logic [1:0] cfg_space_i,
    input logic [14:0] cfg_addr_i,
    input logic [143:0] cfg_data_i,
    input logic start_i,
    input logic [15:0][8:0] tokens_i,
    output logic idle_o,error_o,valid_o,
    input logic ready_i,
    output logic [3:0] token_o,word_o,stage_o,
    output logic [2:0] layer_o,
    output logic [127:0] data_o,
    output logic [7:0] issue_o,commit_o,crc_o
);
    import groq_pkg::*;
    typedef logic signed [31:0] fx;
    typedef logic signed [63:0] wide;
    typedef enum logic [1:0] {IDLE,EXECUTE,LINEAR,READOUT} state_t;
    localparam logic [15:0] BEGIN_RANGE=1, EMBED=2, RMS=3, PACK_ROW=4, TILE=5,
        ROPE=6, SAVE_KV=7, SCORE=8, EXPONENT=9, MIX=10, ADD=11, SWIGLU=12, OUTPUT_ROWS=13;
    localparam logic [4:0] QKV=0, ATTN_OUT=1, GATE_UP=2, DOWN=3;
    state_t state;
    logic [127:0] cfg[0:25436];
    logic [143:0] code[0:4095];
    logic [11:0] pc;
    groq_vliw_instr_t cmd;
    assign cmd=code[pc];
    wire [15:0] op=cmd.imm16;
    wire [2:0] layer=cmd.trace_tag[2:0];
    wire [3:0] r=cmd.src_stream_a[3:0];
    wire [2:0] head=cmd.src_stream_b[2:0];
    wire [4:0] dst=cmd.dst_stream;
    wire [4:0] tile=cmd.mem_base_addr[4:0];
    wire [3:0] block_id=cmd.sxm_shift_amt[3:0];
    wire [1:0] chunk=cmd.mem_stride[1:0];
    wire [14:0] base=15'(3449*layer);
    logic [3:0] first;
    logic [4:0] stop_pos,kv_len[5];
    logic [15:0][8:0] tokens;
    fx x[16][64],a[16][192],qkv[16][128],ff[16][352],down[16][64],peak[16];
    fx kv[5][16][64];
    logic signed [7:0] packed_a[16][192];
    wide scores[16],factor[16],best,den;
    logic [1:0] att_phase;
    logic [9:0] att_key;
    logic [2:0] chip;
    logic [4:0] beat;
    logic [6:0] dstrow;
    logic [31:0][31:0] dots;
    logic err,broken,complete,returning;
    wire [3:0] bank={chunk,chip[1:0]};
    wire [127:0] activation;
    wire active_beat=beat[3:0]>=first && {1'b0,beat[3:0]}<stop_pos;
    for(genvar j=0;j<16;j++) begin : pack_lane
        assign activation[8*j+:8]=active_beat ? packed_a[beat[3:0]][bank*16+j] : 8'd0;
    end
    wire [127:0] dma_word=beat[4] ? activation : cfg[int'(base)+tile*128+chip*16+int'(beat[3:0])];
    assign idle_o=rst_n && state==IDLE && !error_o;
    assign valid_o=state==READOUT && !error_o;
    assign error_o=err || broken || |crc_o;
    for(genvar j=0;j<4;j++) begin : out_lane
        assign data_o[32*j+:32]=x[token_o][word_o*4+j];
    end
    wire legal_tile=cmd.mem_base_addr<23 && cmd.mem_stride<3 &&
        ((dst==QKV && block_id<4 && chunk==0) ||
         (dst==ATTN_OUT && block_id<2 && chunk==0) ||
         (dst==GATE_UP && block_id<11 && chunk==0) ||
         (dst==DOWN && block_id<2)) && cmd.sxm_shift_amt<16;
    groq_linear32 #(.P_PROGRAM(1)) mac(
        .clk(clk),.rst_n(rst_n),.go_i(state==EXECUTE && op==TILE && legal_tile),.inject_i(1'b0),
        .imem_we_i(cfg_valid_i && idle_o && cfg_space_i==1 && cfg_addr_i<2048),
        .imem_addr_i(cfg_addr_i[10:0]),.imem_data_i(cfg_data_i),
        .chip_o(chip),.beat_o(beat),.word_i(dma_word),.valid_o(returning),.done_o(complete),
        .bad_o(broken),.row_o(dstrow),.dots_o(dots),.fired_o(issue_o),.commit_o(commit_o),.crc_o(crc_o));

    function automatic fx param32(input int offset,index);
        return cfg[int'(base)+offset+index/4][(index%4)*32+:32];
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
    function automatic wide dot8(input logic [3:0] prev);
        wide v;
        v=0;
        for(int k=0;k<8;k++)
            v=v+wide'(qkv[r][8*head+k])*wide'(kv[layer][prev][8*(int'(head)/2)+k]);
        return v;
    endfunction
    function automatic fx dequant(input fx sum,input fx mx,input fx scale);
        return fx'(divround(wide'(sum)*wide'(mx)*wide'(scale),64'sd2130706432));
    endfunction
    always_ff @(posedge clk) if(cfg_valid_i && idle_o) begin
        if(cfg_space_i==0 && cfg_addr_i<25437) cfg[cfg_addr_i]<=cfg_data_i[127:0];
        if(cfg_space_i==2 && cfg_addr_i<4096) code[cfg_addr_i[11:0]]<=cfg_data_i;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            state<=IDLE;pc<=0;err<=0;stage_o<=0;layer_o<=0;token_o<=0;word_o<=0;
            first<=0;stop_pos<=0;att_phase<=0;att_key<=0;
            for(int i=0;i<5;i++) kv_len[i]<=0;
        end else if(|crc_o) err<=1;
        else if(!error_o) begin
            stage_o<=0;
            if(start_i && (!idle_o || cfg_valid_i)) err<=1;
            if(cfg_valid_i) begin
                if(!idle_o || cfg_space_i==3 || (cfg_space_i==0 && cfg_addr_i>=25437) ||
                   (cfg_space_i==1 && cfg_addr_i>=2048) || (cfg_space_i==2 && cfg_addr_i>=4096)) err<=1;
                // Replacing weights or the projection kernel invalidates cached KV.
                if(cfg_space_i!=2) for(int i=0;i<5;i++) kv_len[i]<=0;
            end
            case(state)
                IDLE: if(start_i) begin
                    pc<=0;tokens<=tokens_i;state<=EXECUTE;att_phase<=0;
                end
                EXECUTE: begin
                    pc<=pc+1'b1;
                    layer_o<=layer;
                    stage_o<=cmd.sync_mask[3:0];
                    if(cmd.prec_mode!=15 || cmd.target_slice!=4'(SLICE_ICU) || cmd.trace_tag>=5 ||
                       cmd.icu_op!=0 || cmd.mem_op!=0 || cmd.sxm_op!=0 || cmd.vxm_op!=0 ||
                       cmd.mxm_op!=0 || cmd.nim_op!=0 || cmd.dst_dir_west || cmd.nop_delay_cnt!=0 ||
                       cmd.sync_mask>12 || cmd.src_stream_a>=16 || cmd.src_stream_b>=8 || (pc==0)!=(op==BEGIN_RANGE) ||
                       (pc==4095 && op!=OUTPUT_ROWS)) err<=1;
                    if(op!=BEGIN_RANGE && op!=TILE && op!=OUTPUT_ROWS &&
                       (r<first || {1'b0,r}>=stop_pos)) err<=1;
                    if((att_phase==1 && op!=EXPONENT) || (att_phase==2 && op!=MIX)) err<=1;
                    case(op)
                        BEGIN_RANGE: begin
                            if(cmd.vec_length>16 || cmd.vec_length<={4'b0,r}) err<=1;
                            first<=r;stop_pos<=cmd.vec_length[4:0];
                            for(int i=0;i<5;i++) begin
                                if(r==0) kv_len[i]<=0;
                                else if(kv_len[i]!={1'b0,r}) err<=1;
                            end
                        end
                        EMBED: for(int i=0;i<64;i++)
                            x[r][i]<=fx'(cfg[17245+tokens[r]*16+i/4][(i%4)*32+:32]);
                        RMS: begin
                            wide ss,divisor;
                            if(cmd.mem_base_addr!=3128 && cmd.mem_base_addr!=3144) err<=1;
                            ss=0;
                            for(int i=0;i<64;i++) ss=ss+wide'(x[r][i])*wide'(x[r][i]);
                            divisor=root((ss>>>6)+168);
                            for(int i=0;i<64;i++)
                                a[r][i]<=fx'(divround(wide'(x[r][i])*wide'(param32(int'(cmd.mem_base_addr),i)),divisor));
                        end
                        PACK_ROW: begin
                            wide mx,v;
                            if(cmd.vec_length!=64 && cmd.vec_length!=172) err<=1;
                            mx=1;
                            for(int i=0;i<172;i++) if(i<cmd.vec_length) begin
                                v=wide'(a[r][i]);if(v<0) v=-v;
                                if(v>mx) mx=v;
                            end
                            peak[r]<=fx'(mx);
                            for(int i=0;i<192;i++)
                                packed_a[r][i]<=i<cmd.vec_length ? 8'(divround(wide'(a[r][i])*127,mx)) : 8'd0;
                        end
                        TILE: begin
                            if(!legal_tile) err<=1;
                            pc<=pc;stage_o<=0;state<=LINEAR;
                        end
                        ROPE: for(int i=0;i<48;i++) begin
                            wide u,v,co,si;
                            u=wide'(qkv[r][2*i]);v=wide'(qkv[r][2*i+1]);
                            co=wide'(param32(3160,r*8+(i%4)*2));
                            si=wide'(param32(3160,r*8+(i%4)*2+1));
                            qkv[r][2*i]<=fx'(divround(u*co-v*si,32768));
                            qkv[r][2*i+1]<=fx'(divround(u*si+v*co,32768));
                        end
                        SAVE_KV: begin
                            if(kv_len[layer]!={1'b0,r}) err<=1;
                            for(int i=0;i<64;i++) kv[layer][r][i]<=qkv[r][64+i];
                            kv_len[layer]<={1'b0,r}+1'b1;
                        end
                        SCORE: begin
                            wide hi,s;
                            if(kv_len[layer]<={1'b0,r}) err<=1;
                            hi=-(64'sd1<<60);
                            for(int t=0;t<16;t++) begin
                                s=t<=r ? dot8(4'(t)) : 0;
                                scores[t]<=s;
                                if(t<=r && s>hi) hi=s;
                            end
                            best<=hi;att_phase<=1;att_key<={layer,r,head};
                        end
                        EXPONENT: begin
                            wide sum,idx,w;
                            if(att_phase!=1 || att_key!={layer,r,head}) err<=1;
                            sum=0;
                            for(int t=0;t<16;t++) begin
                                idx=divround((best-scores[t])*11585,64'sd17179869184);
                                w=(t>r || idx>=512) ? 0 : wide'(param32(3192,int'(idx)));
                                factor[t]<=w;
                                sum=sum+w;
                            end
                            if(sum<=0) err<=1;
                            den<=sum;att_phase<=2;
                        end
                        MIX: begin
                            if(att_phase!=2 || att_key!={layer,r,head} || den<=0) err<=1;
                            else for(int k=0;k<8;k++) begin
                                wide num;
                                num=0;
                                for(int t=0;t<16;t++) if(t<=r)
                                    num=num+factor[t]*wide'(kv[layer][t][32+(int'(head)/2)*8+k]);
                                a[r][head*8+k]<=fx'(divround(num,den));
                            end
                            att_phase<=0;
                        end
                        ADD: begin
                            if(dst!=ATTN_OUT && dst!=DOWN) err<=1;
                            for(int i=0;i<64;i++) x[r][i]<=x[r][i]+(dst==ATTN_OUT ? a[r][i]:down[r][i]);
                        end
                        SWIGLU: for(int k=0;k<172;k++) begin
                            wide g,u,idx,sig;
                            g=wide'(ff[r][k]);u=wide'(ff[r][172+k]);
                            idx=divround(g,128)+256;
                            sig=idx<0 ? 0 : idx>512 ? 65536 : wide'(param32(3320,int'(idx)));
                            a[r][k]<=fx'(divround(divround(g*sig,65536)*u,4096));
                        end
                        OUTPUT_ROWS: begin
                            for(int i=0;i<5;i++) if(kv_len[i]!=stop_pos) err<=1;
                            token_o<=first;word_o<=0;state<=READOUT;
                        end
                        default:err<=1;
                    endcase
                end
                LINEAR: begin
                    if(returning && dstrow>={3'b0,first} && dstrow<{2'b0,stop_pos}) begin
                        for(int j=0;j<32;j++) begin
                            logic [8:0] col;
                            fx raw,y;
                            col={block_id,5'(j)};
                            raw=fx'(dots[j]);
                            if(dst==DOWN && chunk!=0) raw=raw+down[dstrow[3:0]][col[5:0]];
                            y=dequant(raw,peak[dstrow[3:0]],param32(2944,32*tile+j));
                            case(dst)
                                QKV: qkv[dstrow[3:0]][col[6:0]]<=y;
                                ATTN_OUT: a[dstrow[3:0]][col[7:0]]<=y;
                                GATE_UP: ff[dstrow[3:0]][col]<=y;
                                DOWN: down[dstrow[3:0]][col[5:0]]<=chunk==2 ? y : raw;
                                default:err<=1;
                            endcase
                        end
                    end
                    if(complete) begin
                        pc<=pc+1'b1;stage_o<=cmd.sync_mask[3:0];state<=EXECUTE;
                    end
                end
                READOUT: if(ready_i) begin
                    word_o<=word_o+1'b1;
                    if(word_o==15) begin
                        token_o<=token_o+1'b1;
                        if({1'b0,token_o}+1'b1==stop_pos) state<=IDLE;
                    end
                end
                default:err<=1;
            endcase
        end
    end
endmodule
