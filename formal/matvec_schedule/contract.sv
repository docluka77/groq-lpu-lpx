// Abstract arithmetic word, real destination reservation FIFO. Assumes
// the pool permutation and always-ready reducer. Includes grid wrap.
module contract(input logic clk,request,input logic [31:0] operand);
    // @slots
    logic rst_n=0;
    logic [15:0] tick=16'hfff6;
    wire [7:0] grant;
    wire valid,error;
    wire [31:0] data;
    logic [AT_REPLY:1] pending=0;
    logic [31:0] value[1:AT_REPLY];
    wire slot=(tick & (AT_FAST_II-1))==0;
    wire issue=slot && request && rst_n;
    logic [31:0] acc,shadow;
    logic [4:0] occupied;
    always_comb begin
        occupied=0;
        for(int n=1;n<=AT_REPLY;n++) occupied=occupied+pending[n];
    end
    groq_retire_port #(.WIDTH(32),.LG_DEPTH(4)) dut(
        .clk(clk),.rst_n(rst_n),.issue_slot_i(slot),.request_i({7'd0,request}),
        .grant_o(grant),.commit_i(pending[READBACK]),.word_i(value[READBACK]),
        .valid_o(valid),.ready_i(1'b1),.word_o(data),.fault_o(error));
    always @(posedge clk)begin
        rst_n<=1;
        tick<=tick+1;
        pending<={pending[AT_REPLY-1:1],issue};
        value[1]<=operand;
        for(int j=2;j<=AT_REPLY;j++)value[j]<=value[j-1];
        if(pending[AT_CLEAR+1])acc<=0;
        if(pending[AT_EXEC+1])acc<=value[AT_EXEC+1];
        shadow<=acc;
        if(rst_n)begin
            assert(!error && grant==8'(issue));
            assert(!(pending[AT_CLEAR] && pending[AT_EXEC]));
            assert(!(pending[AT_WRITE] && pending[AT_READ]));
            assert(!(pending[AT_SEND] && pending[AT_REPLAY]));
            if(pending[AT_QUANT]) assert(shadow==value[AT_QUANT]);
            assert(valid==pending[AT_REPLY]);
            if(valid)assert(data==value[AT_REPLY]);
            assert(dut.reserved==occupied);
            cover(dut.reserved==14 && valid);
            cover(pending[AT_QUANT] && acc!=shadow && shadow!=0);
        end
    end
endmodule
