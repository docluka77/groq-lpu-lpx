// Two resident contexts. A grant runs one single-position Transformer
// through five layers, then holds each logit block until accepted.
// A new sequence logically invalidates one user's KV by resetting length.
module groq_story_decode #(parameter bit CLUSTER=0, EXTERNAL=0, parameter int KV_UNROLL=1, parameter bit FAST_LAUNCH=0)(
    input logic clk,rst_n,load_i,
    input logic [14:0] address_i,
    input logic [127:0] image_i,
    input logic [1:0] request_i,restart_i,feedback_i,
    input logic [1:0][8:0] token_i,
    output logic [1:0] grant_o,
    output logic valid_o, owner_o,error_o,
    input logic ready_i,
    output logic [8:0] position_o,best_o,
    output logic [3:0] block_o,stage_o,
    output logic [2:0] layer_o,
    output logic [31:0][31:0] logits_o,
    output logic [7:0] fire_o,commit_o,crc_o,
    output logic tile_request_o,
    output logic [7:0] tile_index_o,
    output logic [3:0][127:0] activation_o,
    input logic tile_valid_i,tile_done_i,
    input logic [31:0][31:0] tile_data_i
);
    typedef logic signed [31:0] fx;
    typedef logic signed [63:0] wide;
    typedef enum logic [3:0] {IDLE,EMBED,NORM,QUANT,LAUNCH,LINEAR,ROTARY,STORE,
                    MAXIMUM,ACCUM,FINISH,RESIDUAL,ACT,RESULT} state_t;
    state_t state;
    logic [127:0] cfg[0:28524];
    fx kv[0:5119][64];
    fx x[64],a[192],qkv[128],ff[352],down[64],peak;
    logic signed [7:0] packed_a[192];
    logic [9:0] length[2];
    logic [8:0] prediction[2],token,scan;
    logic [4:0] tile;
    logic turn,err,broken;
    wire lm=layer_o==5;
    wire [14:0] base=lm ? 17245 : 3449*layer_o;
    wire [12:0] start_row=owner_o*2560+layer_o*512;
    wire [1:0] chunk=tile<17 ? 0 : (tile-17)/2;
    wide maximum[8],num[64],den[8];
    fx highest,candidate;
    wire [1:0] eligible=request_i & {restart_i[1] || length[1]<512,restart_i[0] || length[0]<512};
    wire select_user=eligible[turn] ? turn : ~turn;
    assign grant_o=(state==IDLE && rst_n && !load_i && !error_o && |eligible) ? (2'b01<<select_user) : 0;
    assign valid_o=state==RESULT && rst_n && !error_o;
    assign block_o=tile[3:0];
    assign error_o=err || broken;
    for(genvar j=0;j<32;j++) assign logits_o[j]=down[j];
    always_comb begin
        candidate=highest;
        best_o=prediction[owner_o];
        for(int j=0;j<32;j++) if((tile==0 && j==0) || down[j]>candidate) begin
            candidate=down[j];best_o={tile[3:0],5'(j)};
        end
    end
    logic [31:0][31:0] dots;
    logic returning,complete;
    assign tile_request_o=state==LINEAR;
    assign tile_index_o=8'(layer_o*23+tile);
    if(EXTERNAL) begin : external_matrix
        for(genvar s=0;s<4;s++) for(genvar j=0;j<16;j++)
            assign activation_o[s][8*j+:8]=packed_a[chunk*64+16*s+j];
        assign returning=tile_valid_i;assign complete=tile_done_i;
        assign dots=tile_data_i;assign broken=0;
        assign fire_o=0;assign commit_o=0;assign crc_o=0;
    end else if(CLUSTER) begin : network
        wire [2:0] chip;
        wire [4:0] beat;
        wire [6:0] rowid;
        wire [127:0] act;
        wire response;
        for(genvar j=0;j<16;j++)
            assign act[8*j+:8]=packed_a[chunk*64+chip[1:0]*16+j];
        wire [127:0] word=beat[4] ? (beat==16 ? act : 128'd0) :
                         cfg[base+tile*128+chip*16+beat[3:0]];
        groq_linear32 mac(.clk(clk),.rst_n(rst_n),.go_i(state==LAUNCH),.inject_i(1'b1),
            .chip_o(chip),.beat_o(beat),.word_i(word),.valid_o(response),.done_o(complete),
            .bad_o(broken),.row_o(rowid),.dots_o(dots),.fired_o(fire_o),.commit_o(commit_o),.crc_o(crc_o));
        assign returning=response && rowid==0;
    end else begin : resident
        // Eight parallel 16x16 signed tiles, one inner dimension per clock.
        fx sums[8][16];
        logic [4:0] step;
        assign broken=0;
        assign fire_o=0;assign commit_o=0;assign crc_o=0;
        assign returning=state==LINEAR && step==16;
        assign complete=returning;
        always_ff @(posedge clk) begin
            if(state==LAUNCH) step<=0;
            if(state==LINEAR && step<16) begin
                for(int s=0;s<8;s++) begin
                    logic [127:0] w;
                    w=cfg[base+tile*128+s*16+step];
                    for(int j=0;j<16;j++)
                        sums[s][j]<=(step==0 ? 0 : sums[s][j])+
                           fx'(packed_a[chunk*64+(s%4)*16+step])*fx'($signed(w[j*8+:8]));
                end
                step<=step+1'b1;
            end
        end
        for(genvar j=0;j<32;j++) begin
            localparam int S=(j/16)*4;
            assign dots[j]=sums[S][j%16]+sums[S+1][j%16]+sums[S+2][j%16]+sums[S+3][j%16];
        end
    end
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
    function automatic fx dequant(input fx sum,input fx mx,input fx scale);
        return fx'(divround(wide'(sum)*wide'(mx)*wide'(scale),64'sd2130706432));
    endfunction
    always_ff @(posedge clk) if(load_i && state==IDLE && address_i<28525 &&
        (!EXTERNAL || address_i>=19293 || (address_i<17245 && address_i%3449>=2944)))
        cfg[address_i]<=image_i;
    always_ff @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin
            state<=IDLE;tile<=0;stage_o<=0;err<=0;turn<=0;owner_o<=0;
            layer_o<=0;position_o<=0;length[0]<=0;length[1]<=0;
        end else if(!error_o) begin
            stage_o<=0;
            if(load_i && (state!=IDLE || address_i>=28525)) err<=1;
            case(state)
                IDLE: if(|grant_o) begin
                    if(feedback_i[select_user] && (restart_i[select_user] || length[select_user]==0)) err<=1;
                    owner_o<=select_user;turn<=~select_user;
                    position_o<=restart_i[select_user] ? 0 : length[select_user][8:0];
                    token<=feedback_i[select_user] ? prediction[select_user] : token_i[select_user];
                    tile<=0;layer_o<=0;state<=EMBED;
                end
                EMBED:begin
                    for(int i=0;i<64;i++) x[i]<=param32(19309,token*64+i);
                    state<=NORM;
                end
                NORM: begin
                    wide ss,divisor;
                    ss=0;
                    for(int i=0;i<64;i++) ss=ss+wide'(x[i])*wide'(x[i]);
                    divisor=root((ss>>>6)+168);
                    for(int i=0;i<64;i++)
                        a[i]<=fx'(divround(wide'(x[i])*wide'(param32(lm ? 19293 : base+(tile==0 ? 3128:3144),i)),divisor));
                    stage_o<=lm ? 10 : tile==0 ? 1:6;state<=QUANT;
                end
                QUANT:begin
                    wide mx,v;
                    mx=1;
                    for(int i=0;i<172;i++) if(i<64 || tile==17) begin
                        v=wide'(a[i]);if(v<0) v=-v;
                        if(v>mx) mx=v;
                    end
                    peak<=fx'(mx);
                    for(int i=0;i<192;i++) begin
                        if(i<64 || (tile==17 && i<172)) packed_a[i]<=8'(divround(wide'(a[i])*127,mx));
                        else packed_a[i]<=0;
                    end
                    state<=FAST_LAUNCH ? LINEAR : LAUNCH;
                end
                LAUNCH:state<=LINEAR;
                LINEAR:begin
                    if(returning) begin
                        for(int j=0;j<32;j++) begin
                            int col;
                            fx raw,y;
                            col=32*((tile-17)%2)+j;
                            raw=fx'(dots[j]);
                            if(tile>=19) raw=raw+down[col];
                            y=dequant(raw,peak,param32(base+2944,32*tile+j));
                            if(lm) down[j]<=raw;
                            else if(tile<4) qkv[32*tile+j]<=y;
                            else if(tile<6) a[32*(tile-4)+j]<=y;
                            else if(tile<17) ff[32*(tile-6)+j]<=y;
                            else down[col]<=tile<21 ? raw : y;
                        end
                    end
                    if(complete && lm) state<=RESULT;
                    else if(complete) begin
                        tile<=tile+1'b1;
                        case(tile)
                            3:begin stage_o<=2;state<=ROTARY;end
                            5,22:state<=RESIDUAL;
                            16:begin stage_o<=7;state<=ACT;end
                            default:state<=FAST_LAUNCH ? LINEAR : LAUNCH;
                        endcase
                    end
                end
                ROTARY:begin
                    for(int i=0;i<48;i++) begin
                        wide u,v,co,si;
                        u=wide'(qkv[2*i]);v=wide'(qkv[2*i+1]);
                        co=wide'(param32(27501,position_o*8+(i%4)*2));
                        si=wide'(param32(27501,position_o*8+(i%4)*2+1));
                        qkv[2*i]<=fx'(divround(u*co-v*si,32768));
                        qkv[2*i+1]<=fx'(divround(u*si+v*co,32768));
                    end
                    state<=STORE;stage_o<=3;
                end
                STORE:begin
                    for(int j=0;j<64;j++) kv[start_row+position_o][j]<=qkv[64+j];
                    for(int h=0;h<8;h++) maximum[h]<=-(64'sd1<<60);
                    scan<=0;state<=MAXIMUM;
                end
                MAXIMUM,ACCUM:begin
                    for(int h=0;h<8;h++) begin
                        wide max_acc,den_acc;
                        wide num_acc[8];
                        max_acc=maximum[h];
                        den_acc=(scan==0 ? 64'sd0 : den[h]);
                        for(int j=0;j<8;j++) num_acc[j]=(scan==0 ? 64'sd0 : num[h*8+j]);
                        for(int u=0;u<KV_UNROLL;u++) begin
                            int p;
                            p=int'(scan)+u;
                            if(p<=int'(position_o)) begin
                                wide dot,idx,weight;
                                dot=0;
                                for(int j=0;j<8;j++)
                                    dot=dot+wide'(qkv[h*8+j])*wide'(kv[start_row+p][(h/2)*8+j]);
                                if(state==MAXIMUM) begin
                                    if(dot>max_acc) max_acc=dot;
                                end else begin
                                    idx=divround((max_acc-dot)*11585,64'sd17179869184);
                                    weight=idx>=512 ? 0 : wide'(param32(base+3192,int'(idx)));
                                    den_acc=den_acc+weight;
                                    for(int j=0;j<8;j++)
                                        num_acc[j]=num_acc[j]+weight*wide'(kv[start_row+p][32+(h/2)*8+j]);
                                end
                            end
                        end
                        if(state==MAXIMUM) maximum[h]<=max_acc;
                        else begin
                            den[h]<=den_acc;
                            for(int j=0;j<8;j++) num[h*8+j]<=num_acc[j];
                        end
                    end
                    if(int'(scan)+KV_UNROLL>int'(position_o)) begin
                        scan<=0;
                        if(state==MAXIMUM) state<=ACCUM;
                        else state<=FINISH;
                    end else scan<=scan+9'(KV_UNROLL);
                end
                FINISH:begin
                    for(int j=0;j<64;j++) a[j]<=fx'(divround(num[j],den[j/8]));
                    state<=QUANT;stage_o<=4;
                end
                RESIDUAL:begin
                    for(int i=0;i<64;i++) x[i]<=x[i]+(tile==6 ? a[i]:down[i]);
                    stage_o<=tile==6 ? 5:9;state<=NORM;
                    if(tile!=6) begin layer_o<=layer_o+1'b1;tile<=0;end
                end
                ACT:begin
                    for(int k=0;k<172;k++) begin
                        wide g,u,idx,sig;
                        g=wide'(ff[k]);u=wide'(ff[172+k]);
                        idx=divround(g,128)+256;
                        sig=idx<0 ? 0 : idx>512 ? 65536 : wide'(param32(base+3320,int'(idx)));
                        a[k]<=fx'(divround(divround(g*sig,65536)*u,4096));
                    end
                    stage_o<=8;state<=QUANT;
                end
                RESULT: if(ready_i) begin
                    prediction[owner_o]<=best_o;highest<=candidate;
                    if(tile==15) begin
                        length[owner_o]<=10'(position_o)+1'b1;
                        state<=IDLE;
                    end else begin tile<=tile+1'b1;state<=FAST_LAUNCH ? LINEAR : LAUNCH;end
                end
                default:err<=1;
            endcase
        end
    end
endmodule
