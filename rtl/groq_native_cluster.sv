// Compiled Q12 cluster. No layer PC, command opcode, or operation sequencer.
// The ICU dispatches all eight slice slots. MEM_W sources vectors, SXM
// permutes, VXM executes, MEM_E retires the compiler-scheduled write tag.
// Config space 0 = 128-bit parameter image, 1 = linear32 instruction image,
// 2 = native ICU instruction banks. A start resets only the ICU, never KV.
module groq_native_cluster(
    input logic clk,rst_n,cfg_valid_i,
    input logic [1:0] cfg_space_i,
    input logic [17:0] cfg_addr_i,
    input logic [143:0] cfg_data_i,
    input logic start_i,
    input logic [15:0][8:0] tokens_i,
    output logic idle_o,error_o,valid_o,
    input logic ready_i,
    output logic [3:0] token_o,word_o,
    output logic [127:0] data_o,
    output logic [7:0] issue_o,commit_o,crc_o,
    output logic [15:0] pc_o,trace_o
);
    import groq_pkg::*;
    typedef logic signed [31:0] fx;
    typedef logic signed [63:0] wide;
    typedef struct packed {
        logic [3:0] file_id;
        logic [2:0] layer;
        logic [3:0] row;
        logic [4:0] vec;
    } addr_t;
    localparam logic [3:0] X=0,A=1,QKV=2,KV=3,FF=4,DOWN=5,EMB=6,PEAK=8,
        PACKED=9,SCORES=10,MASS=11,CTX=12,SUM=15;
    localparam logic [3:0] Q12=8;
    logic [127:0] cfg[0:25436];
    logic [15:0][8:0] tokens;
    fx x[16][64],a[16][192],qkv[16][128],ff[16][352],down[16][64],peak[16];
    logic signed [7:0] packed_a[16][192];
    logic [3:0] first;
    logic [4:0] stop_pos,kv_len[5];
    logic [1:0] kv_next[5];
    logic running,busy,err;
    wire [7:0][143:0] slots;
    wire [7:0] fire;
    wire halt,drain,imem_fault,broken,complete,returning,kv_fault;
    addr_t out_addr;
    assign idle_o=rst_n && !running && !error_o;
    assign error_o=err || broken;
    assign valid_o=running && !busy && drain && !error_o;
    assign token_o=out_addr.row;
    assign word_o=out_addr.vec[3:0];
    for(genvar k=0;k<4;k++) begin : host_lane
        assign data_o[32*k+:32]=x[token_o][4*word_o+k];
    end
    groq_native_imem imem(.clk(clk),.rst_n(rst_n && running),
        .enable_i(running && !busy && !error_o && (!drain || ready_i)),
        .we_i(cfg_valid_i && idle_o && cfg_space_i==2),.address_i(cfg_addr_i),
        .data_i(cfg_data_i),.slots_o(slots),.valid_o(fire),.pc_o(pc_o),
        .drain_o(drain),.drain_addr_o(out_addr),.halt_o(halt),.fault_o(imem_fault));
    always_ff @(posedge clk) if(cfg_valid_i && idle_o && cfg_space_i==0 && cfg_addr_i<25437)
        cfg[cfg_addr_i[14:0]]<=cfg_data_i[127:0];

    // Slot fields are consumed in their own slices. The slot-5 tag has no
    // fanout to data or control logic, including on a zero-tag program.
    assign trace_o=slots[5][15:0];
    wire [3:0] rd_op=slots[1][135:132],wr_op=slots[7][135:132];
    wire [3:0] sx_op=slots[2][131:128],vx_op=slots[3][127:124],mx_op=slots[4][123:120];
    wire [7:0] span=slots[1][47:40],stride=slots[1][55:48];
    addr_t src,dst;
    assign src=slots[1][71:56];
    assign dst=slots[7][71:56];
    wire [3:0] r=src.row;
    wire [2:0] h=stride[2:0];
    wire [2:0] layer=src.layer;
    wire [4:0] idx=src.vec;
    wire set_range=fire[1] && rd_op==MEM_STRIDE_CFG;
    wire vector_issue=fire[3] && vx_op!=VXM_NOP;
    wire launch=fire[4] && mx_op==MXM_SYSTOLIC_EXEC;
    wire store_kv=fire[7] && wr_op==MEM_WRITE_EAST && dst.file_id==KV;
    wire fetch_kv=vector_issue && src.file_id==KV;
    wire output_fire=fire[7] && wr_op==MEM_READ_WEST;
    function automatic fx param32(input logic [2:0] l,input int offset,index);
        return cfg[3449*l+offset+index/4][(index%4)*32+:32];
    endfunction
    function automatic wide rounded_shift(input wide v,input int n);
        wide bias;
        bias=64'sd1<<(n-1);
        return v<0 ? -((-v+bias)>>>n) : (v+bias)>>>n;
    endfunction

    // MXM tile reservation. Only the return address, scale row and K bank
    // live across the DMA/issue/drain handshake. The ICU holds subsequent PCs.
    logic [2:0] mat_layer;
    logic [4:0] mat_tile;
    logic [3:0] mat_column;
    logic [3:0] mat_file;
    logic [1:0] part;
    wire [2:0] chip;
    wire [4:0] beat;
    wire [6:0] dstrow;
    wire [31:0][31:0] dots;
    wire [3:0] bank={part,chip[1:0]};
    wire active_beat=beat[3:0]>=first && {1'b0,beat[3:0]}<stop_pos;
    wire [127:0] activation;
    for(genvar j=0;j<16;j++) begin : pack_lane
        assign activation[8*j+:8]=active_beat ? packed_a[beat[3:0]][bank*16+j] : 8'd0;
    end
    wire [127:0] dma_word=beat[4] ? activation :
        cfg[3449*mat_layer+mat_tile*128+chip*16+int'(beat[3:0])];
    groq_linear32 #(.P_PROGRAM(1)) mac(
        .clk(clk),.rst_n(rst_n),.go_i(launch),.inject_i(1'b0),
        .imem_we_i(cfg_valid_i && idle_o && cfg_space_i==1 && cfg_addr_i<2048),
        .imem_addr_i(cfg_addr_i[10:0]),.imem_data_i(cfg_data_i),
        .chip_o(chip),.beat_o(beat),.word_i(dma_word),.valid_o(returning),.done_o(complete),
        .bad_o(broken),.row_o(dstrow),.dots_o(dots),.fired_o(issue_o),.commit_o(commit_o),.crc_o(crc_o));
    function automatic fx dequant(input fx raw,mx,scale);
        wide v;
        v=wide'(raw)*wide'(mx)*wide'(scale);
        return fx'(v<0 ? -((-v+1065353216)/2130706432) : (v+1065353216)/2130706432);
    endfunction

    // Each K/V pair goes through the SECDED path. There is no hidden
    // software mirror or rollback of the prefix on resetting the ICU.
    wire [511:0] kv_in,kv_out;
    wire kv_valid;
    for(genvar j=0;j<8;j++) begin : kv_lane
        assign kv_in[32*j+:32]=qkv[r][64+8*idx[1:0]+j];
        assign kv_in[256+32*j+:32]=qkv[r][96+8*idx[1:0]+j];
    end
    groq_native_kv cache(.clk(clk),.rst_n(rst_n),.read_i(fetch_kv),.write_i(store_kv),
        .layer_i(layer),.pos_i(fetch_kv ? idx[3:0]:r),.group_i(fetch_kv ? h[2:1]:idx[1:0]),
        .data_i(kv_in),.data_o(kv_out),.valid_o(kv_valid),.fault_o(kv_fault));

    // MEM operand ports. Heads are packed at stride eight. The 172-channel
    // Up matrix starts twelve lanes into the last Gate vector.
    fx plain[16],rhs[16],third[16],coeff[16];
    wide scores[16],best;
    logic [31:0] factor[16],den;
    fx values[16][8];
    wire [511:0] sx_in,sx_out,unused_perm;
    wire sx_valid;
    always_comb begin
        for(int j=0;j<16;j++) begin
            int c;
            wide bin_id;
            bin_id=0;
            c=16*idx+j;
            plain[j]=0;rhs[j]=0;third[j]=0;coeff[j]=0;
            if(vector_issue && j<span) case(src.file_id)
                EMB: plain[j]=fx'(cfg[17245+tokens[r]*16+c/4][32*(j%4)+:32]);
                X: begin
                    plain[j]=x[r][c];
                    rhs[j]=(vx_op==VXM_REDUCE_SUM) ? plain[j] : param32(layer,stride[0]?3144:3128,c);
                end
                A: begin
                    plain[j]=a[r][c];
                    if(vx_op==VXM_VADD) rhs[j]=x[r][c];
                    else if(vx_op==VXM_QUANT_CLIP) rhs[j]=127;
                    else rhs[j]=plain[j]<0 ? -plain[j] : plain[j];
                end
                QKV: begin
                    plain[j]=qkv[r][c];
                    rhs[j]=param32(layer,3160,r*8+(j%8)/2*2);
                    coeff[j]=param32(layer,3160,r*8+(j%8)/2*2+1);
                    if(j%2==0) coeff[j]=-coeff[j];
                end
                KV: plain[j]=qkv[r][h*8+j];
                MASS: begin
                    plain[j]=fx'(factor[j]);
                    rhs[j]=values[j][idx[2:0]];
                end
                FF: begin
                    plain[j]=ff[r][c];
                    bin_id=rounded_shift(wide'(plain[j]),7)+256;
                    rhs[j]=bin_id<0 ? 0 : bin_id>512 ? 65536 : param32(layer,3320,int'(bin_id));
                    third[j]=ff[r][172+c];
                end
                DOWN: begin plain[j]=down[r][c];rhs[j]=x[r][c];end
                default: ;
            endcase
        end
    end
    for(genvar j=0;j<16;j++) begin : input_lane
        assign sx_in[j*32+:32]=plain[j];
    end
    groq_sxm_slice #(.P_ELEM_BITS(32),.P_STREAM_WIDTH(512)) sxm(
        .clk(clk),.rst_n(rst_n),.sxm_op_i(sx_op),.shift_amt_i('0),.src_lane_i('0),
        .butterfly_mask_i(slots[2][35:32]),.transpose_idx_i('0),.rope_neg_even_en_i(1'b0),
        .stream_in_valid_i(vector_issue),.stream_in_data_i(sx_in),.stream_out_valid_o(sx_valid),
        .stream_out_data_o(sx_out),.perm_comb_data_o(unused_perm));

    typedef struct packed {
        addr_t dest;
        logic [2:0] head;
        logic [3:0] op;
    } tag_t;
    tag_t tag[1:11];
    fx a1[16],b1[16],c1[16],d1[16];
    always_ff @(posedge clk) begin
        if(vector_issue) begin
            tag[1]<={dst,h,vx_op};
            for(int j=0;j<16;j++) begin
                a1[j]<=plain[j];b1[j]<=rhs[j];c1[j]<=third[j];d1[j]<=coeff[j];
            end
        end
        for(int s=2;s<=11;s++) tag[s]<=tag[s-1];
    end
    wire [15:0] lane_live,exp_live,zero,div_live,div_fault;
    wire signed [63:0] product[16];
    wire [8:0] bin_addr[16];
    wire [31:0] mass[16];
    wire signed [31:0] quotient[16];
    wire [15:0] visible=16'hffff>>(15-tag[1].dest.row);
    wire [3:0] wr=tag[3].dest.row;
    wire [4:0] widx=tag[3].dest.vec;
    wire [3:0] wfile=tag[3].dest.file_id;
    wire vx_valid=lane_live[0];
    wire div_in=vx_valid && (tag[3].op==VXM_RMSNORM_RED || wfile==PACKED || wfile==CTX);
    wire mix_in=vx_valid && wfile==CTX;
    logic [31:0] rms[16];
    wide sumsq[16];
    wide total;
    logic [31:0] peak16,sum_mass;
    always_comb begin
        total=0;peak16=1;sum_mass=0;
        for(int j=0;j<16;j++) begin
            total=total+product[j];
            if(product[j][31:0]>peak16) peak16=product[j][31:0];
            sum_mass=sum_mass+mass[j];
        end
    end
    wire [31:0] divisor=mix_in ? den : wfile==PACKED ? peak[wr] : rms[wr];
    wire root_valid;
    wire [31:0] root;
    wire [63:0] norm_sum=total+(widx==0 ? 64'sd0 : sumsq[wr]);
    groq_q12_root sqrt_unit(.clk(clk),.rst_n(rst_n),
        .valid_i(vx_valid && wfile==SUM && widx==3),
        .radicand_i((norm_sum>>6)+64'd168),.valid_o(root_valid),.result_o(root));
    for(genvar j=0;j<16;j++) begin : arithmetic
        wire signed [31:0] perm=fx'(sx_out[j*32+:32]);
        wire signed [31:0] operand_b=tag[1].dest.file_id==SCORES ?
            (j<8 ? fx'(kv_out[32*j+:32]) : 32'sd0) : b1[j];
        groq_vxm_q12_lane lane(.clk(clk),.rst_n(rst_n),.valid_i(sx_valid),.op_i(tag[1].op),
            .a_i(tag[1].op==VXM_MAX_ELEM ? 32'sd1 : tag[1].op==VXM_VFMA ? a1[j] : perm),.b_i(operand_b),
            .c_i(tag[1].op==VXM_VFMA ? perm : c1[j]),.d_i(d1[j]),
            .valid_o(lane_live[j]),.data_o(product[j]));
        groq_q12_exp expo(.clk(clk),.rst_n(rst_n),
            .valid_i(sx_valid && tag[1].op==VXM_SOFTMAX_EXP),
            .masked_i(!visible[j]),.maximum_i(best),.score_i(scores[j]),
            .valid_o(exp_live[j]),.zero_o(zero[j]),.index_o(bin_addr[j]));
        assign mass[j]=zero[j] ? 0 : param32(tag[3].dest.layer,3192,int'(bin_addr[j]));
        groq_q12_div divide(.clk(clk),.rst_n(rst_n),.valid_i(div_in && (!mix_in || j==0)),
            .num_i(mix_in ? total : product[j]),.den_i(divisor),
            .valid_o(div_live[j]),.fault_o(div_fault[j]),.result_o(quotient[j]));
    end
    logic [9:0] mass_key,score_key;
    logic mass_ready;
    logic [4:0] score_count;
    wire [3:0] dr=tag[11].dest.row;
    wire [4:0] dvec=tag[11].dest.vec;
    wire [3:0] dfile=tag[11].dest.file_id;
    wire [9:0] key_now={layer,r,h};
    wire [9:0] key_write={tag[3].dest.layer,wr,tag[3].head};
    wire missing_mass=vector_issue && src.file_id==MASS && (!mass_ready || mass_key!=key_now);
    wire invalid_prefix=set_range && |{(kv_len[0]!={1'b0,idx[3:0]}),
        (kv_len[1]!={1'b0,idx[3:0]}),(kv_len[2]!={1'b0,idx[3:0]}),
        (kv_len[3]!={1'b0,idx[3:0]}),(kv_len[4]!={1'b0,idx[3:0]})} && idx!=0;
    wire return_row=returning && dstrow>={3'b0,first} && dstrow<{2'b0,stop_pos};
    // Purely local reservation state. A mismatch traps before publishing data.
    always_ff @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            running<=0;busy<=0;err<=0;first<=0;stop_pos<=0;
            mass_ready<=0;score_count<=0;
            for(int i=0;i<5;i++) begin kv_len[i]<=0;kv_next[i]<=0;end
        end else if(!error_o) begin
            if(cfg_valid_i) begin
                if(!idle_o || cfg_space_i==3 || (cfg_space_i==0 && cfg_addr_i>=25437) ||
                   (cfg_space_i==1 && cfg_addr_i>=2048)) err<=1;
                if(cfg_space_i!=2) for(int i=0;i<5;i++) kv_len[i]<=0;
            end
            if(start_i) begin
                if(!idle_o || cfg_valid_i) err<=1;
                running<=1;mass_ready<=0;score_count<=0;
            end
            if(halt) begin
                running<=0;
                for(int i=0;i<5;i++) if(kv_len[i]!=stop_pos || kv_next[i]!=0) err<=1;
            end
            if((running && imem_fault) || |crc_o || kv_fault || |div_fault || missing_mass || invalid_prefix) err<=1;
            if(|fire && (!(&fire) || slots[0][119:116]!=0 || slots[6][123:120]!=0)) err<=1;
            if(output_fire && (out_addr.file_id!=X || out_addr.layer!=4 || out_addr.vec>15 ||
                               out_addr.row<first || {1'b0,out_addr.row}>=stop_pos)) err<=1;
            if(set_range) begin
                if(src[15:4]!=0 || span>16 || span<={4'd0,idx[3:0]}) err<=1;
                first<=idx[3:0];stop_pos<=span[4:0];
                if(idx==0) for(int i=0;i<5;i++) begin kv_len[i]<=0;kv_next[i]<=0;end
            end
            if(vector_issue || launch || store_kv) begin
                if(rd_op!=MEM_READ_EAST || wr_op!=MEM_WRITE_EAST ||
                   src.layer>=5 || dst.layer!=src.layer || dst.row!=r ||
                   slots[1][101:97]!=2 || slots[7][111:107]!=(store_kv ? 2:4)) err<=1;
            end
            if(vector_issue && (slots[3][115:112]!=Q12 || slots[3][111:107]!=3 ||
               slots[3][101:97]!=4 || slots[2][111:107]!=2 || slots[2][101:97]!=3 ||
               sx_op==SXM_NOP || span>16 || span==0 || r<first || {1'b0,r}>=stop_pos)) err<=1;
            if(store_kv) begin
                if(kv_len[layer]!={1'b0,r} || kv_next[layer]!=idx[1:0] ||
                    src.file_id!=QKV || dst.vec!=idx || idx>=4) err<=1;
                kv_next[layer]<=kv_next[layer]+1'b1;
                if(idx==3) kv_len[layer]<={1'b0,r}+1'b1;
            end
            if(fetch_kv && (idx>{1'b0,r} || kv_len[layer]<=idx)) err<=1;
            if(kv_valid!=(sx_valid && tag[1].dest.file_id==SCORES)) err<=1;
            if(launch) begin
                if(src.file_id!=PACKED || src.row!=0 || idx>=23 || stride>2 ||
                   slots[4][111:107]!=2 || slots[4][101:97]!=4 ||
                   !(dst.file_id==QKV || dst.file_id==A || dst.file_id==FF || dst.file_id==DOWN)) err<=1;
                busy<=1;
            end
            if(complete) busy<=0;
            if(return_row && !(mat_file==QKV || mat_file==A || mat_file==FF || mat_file==DOWN))
                err<=1;
            if(vx_valid) begin
                if(!(&lane_live)) err<=1;
                case(wfile)
                    SCORES: begin
                        if(widx==0) mass_ready<=0;
                        else if(key_write!=score_key || score_count!=widx) err<=1;
                        score_count<=widx+1'b1;
                    end
                    MASS: begin
                        if(!(&exp_live) || key_write!=score_key || sum_mass==0 ||
                           score_count!={1'b0,wr}+1'b1) err<=1;
                        mass_ready<=1;
                    end
                    SUM,PEAK,X,QKV,A,CTX,PACKED: ;
                    default: err<=1;
                endcase
            end
            if(div_live[0] && (dfile!=CTX && (!(&div_live) || (dfile!=A && dfile!=PACKED)))) err<=1;
        end
    end

    // Control and pipeline valid bits reset asynchronously. The payload
    // registers use only accepted transactions as their clock enables.
    always_ff @(posedge clk) begin
        if(!error_o) begin
            if(start_i && idle_o) tokens<=tokens_i;
            if(kv_valid) for(int j=0;j<8;j++)
                values[tag[1].dest.vec[3:0]][j]<=fx'(kv_out[256+32*j+:32]);
            if(launch) begin
                mat_layer<=src.layer;mat_tile<=src.vec;mat_column<=dst.vec[3:0];
                mat_file<=dst.file_id;part<=stride[1:0];
            end
            if(return_row) begin
                for(int j=0;j<32;j++) begin
                    logic [8:0] col;
                    fx raw,y;
                    col={mat_column,5'(j)};
                    raw=fx'(dots[j]);
                    if(mat_file==DOWN && part!=0) raw=raw+down[dstrow[3:0]][col[5:0]];
                    y=dequant(raw,peak[dstrow[3:0]],param32(mat_layer,2944,32*mat_tile+j));
                    case(mat_file)
                        QKV: qkv[dstrow[3:0]][col[6:0]]<=y;
                        A: a[dstrow[3:0]][col[7:0]]<=y;
                        FF: ff[dstrow[3:0]][col]<=y;
                        DOWN: down[dstrow[3:0]][col[5:0]]<=part==2 ? y : raw;
                        default: ;
                    endcase
                end
            end
            if(vx_valid) begin
                case(wfile)
                    SUM: sumsq[wr]<=wide'(norm_sum);
                    PEAK: if(widx==0 || peak16>$unsigned(peak[wr])) peak[wr]<=fx'(peak16);
                    SCORES: begin
                        if(widx==0) begin
                            score_key<=key_write;
                            for(int j=1;j<16;j++) scores[j]<=0;
                        end
                        scores[widx[3:0]]<=total;
                        if(widx==0 || total>best) best<=total;
                    end
                    MASS: begin
                        for(int j=0;j<16;j++) factor[j]<=mass[j];
                        den<=sum_mass;mass_key<=key_write;
                    end
                    X: for(int j=0;j<16;j++) x[wr][widx*16+j]<=fx'(product[j]);
                    QKV: for(int j=0;j<16;j++) qkv[wr][widx*16+j]<=fx'(product[j]);
                    A: if(tag[3].op!=VXM_RMSNORM_RED)
                        for(int j=0;j<16;j++) a[wr][widx*16+j]<=fx'(product[j]);
                    CTX,PACKED: ;
                    default: ;
                endcase
            end
            if(root_valid) rms[dr]<=root;
            if(div_live[0]) begin
                case(dfile)
                    A: for(int j=0;j<16;j++) a[dr][16*dvec+j]<=quotient[j];
                    PACKED: begin
                        for(int j=0;j<16;j++) packed_a[dr][16*dvec+j]<=quotient[j][7:0];
                        if(dvec==10) for(int j=176;j<192;j++) packed_a[dr][j]<=0;
                    end
                    CTX: a[dr][8*tag[11].head+int'(dvec)]<=quotient[0];
                    default: ;
                endcase
            end
        end
    end
endmodule
