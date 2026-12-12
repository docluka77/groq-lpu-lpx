// One row, two rows, one row, with arbitrary downstream stalls.
// Row-dependent signed data catches stale or interleaved byte planes.
module check(input logic clk,rst_n,take,corrupt,input logic [23:0] seed);
    logic first=1,stalled;
    logic [3:0] n;
    logic [23:0] word;
    wire pair=n>=3 && n<9;
    wire [3:0] tile=n<3 ? 0 : pair ? 1 : n<12 ? 2 : 3;
    wire row=n>=6 && n<9;
    wire [1:0] plane=n%3;
    wire final_byte=plane==2;
    wire bad_tag=corrupt && n==12;
    wire [23:0] payload=word ^ {24{row}} ^ {8'd0,tile,12'd0};
    wire [31:0] lane={{8{payload[23]}},payload};
    wire [7:0] ready;
    wire [7:0][2:0] src;
    wire [7:0][127:0] data;
    wire [7:0][31:0] tag;
    wire offer,error;
    wire [3:0] tid;
    wire [6:0] rid;
    wire [1023:0] sums;
    for(genvar s=0;s<8;s++) begin
        localparam int D=(s+1)%8;
        assign src[D]=3'(s);
        assign tag[D]={19'd0,tile,6'd0,row,plane} ^ ((s==2 && bad_tag) ? 32'h4 : 0);
        assign data[D]=s%4==0 ? {16{payload[plane*8+:8]}} : 0;
    end
    groq_head_reduce #(.ROWS(2),.DYNAMIC(1)) dut(
        .clk(clk),.rst_n(rst_n),.valid_i(n<=12 ? 8'hff : 8'd0),.ready_o(ready),
        .src_i(src),.tag_i(tag),.data_i(data),.valid_o(offer),.ready_i(take),
        .tile_o(tid),.row_o(rid),.logits_o(sums),.top1_o(),.fault_o(error),.single_i(!pair));
    logic rejected;
    always @(posedge clk) begin
        first<=0;
        assume(rst_n==!first);
        if(!rst_n) begin n<=0;stalled<=0;word<=seed;rejected<=0;end
        else begin
            assert(tid==tile && rid==row && error==rejected);
            assert(offer==(n<12 && final_byte));
            assert(ready==((n<=12 && !bad_tag && !rejected && (!final_byte || take)) ? 8'hff : 0));
            if(offer) assert(sums=={32{lane}});
            if(n<12 && final_byte && !take) stalled<=1;
            if(bad_tag) rejected<=1;
            if(n<=12 && !bad_tag && !rejected && (!final_byte || take)) n<=n+1;
            cover(stalled && n==13);
            cover(stalled && error);
        end
    end
endmodule
