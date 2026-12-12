// Two tiles, one row. Two nonzero shards per group, 16 tied columns
// per half. Exchange halves in tile one to force a tie across tiles.
// Hold the final plane of the first tile for one cycle.
module check(input logic clk,rst_n,input logic signed [19:0] a,b,c,d,
             output logic bad,hit);
    logic [3:0] step;
    logic signed [23:0] x,y,u,v;
    always_ff @(posedge clk) begin
        if(!rst_n) begin
            step<=0;
            x<={{4{a[19]}},a};y<={{4{b[19]}},b};
            u<={{4{c[19]}},c};v<={{4{d[19]}},d};
        end else step<=step+1'b1;
    end
    wire second=step>=4;
    wire [1:0] p=step==3 ? 2 : step[1:0];
    wire [7:0] valid=step<7 ? 255 : 0;
    wire take=step!=2;
    logic [7:0] accept;
    logic [7:0][2:0] src;
    logic [7:0][127:0] words;
    logic [7:0][31:0] tag;
    for(genvar s=0;s<8;s++) begin : send
        localparam int D=(s+1)%8;
        wire [23:0] value=(s==0 || s==4) ? ((second ^ (s==4)) ? u : x)
                       : (s==3 || s==7) ? ((second ^ (s==7)) ? v : y) : 24'b0;
        assign words[D]={16{value[p*8+:8]}};
        assign src[D]=3'(s);
        assign tag[D]={22'b0,second,7'b0,p};
    end
    logic offer,err;
    logic [31:0][31:0] results;
    logic [8:0] best;
    logic [6:0] row;
    logic [3:0] tile;
    groq_head_reduce #(.ROWS(1)) dut(.clk(clk),.rst_n(rst_n),
        .valid_i(valid),.ready_o(accept),.src_i(src),.tag_i(tag),.data_i(words),
        .valid_o(offer),.ready_i(take),.tile_o(tile),.row_o(row),
        .logits_o(results),.top1_o(best),.fault_o(err));
    wire signed [31:0] left=$signed(x)+$signed(y);
    wire signed [31:0] right=$signed(u)+$signed(v);
    wire [1023:0] expected=second ? {{16{left}},{16{right}}} : {{16{right}},{16{left}}};
    wire [8:0] winner=(left<right) ? 9'd16 : 9'd0;
    assign bad=rst_n && (err || row!=0 || offer!=(step==2 || step==3 || step==6) ||
        accept!=(take ? valid : 8'd0) || tile!=(step>=7 ? 2 : second ? 1 : 0) ||
        (offer && (results!=expected || best!=winner)));
    assign hit=rst_n && step==6 && offer && best==16 && left<0 && right<0;
    logic first=1;
    always @(posedge clk) begin
        first <= 0;
        assume(rst_n == !first);
        assert(!bad);
        cover(hit);
    end
endmodule
