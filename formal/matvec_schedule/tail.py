"""Bind the actual lookahead state transitions to the shared west-port contract."""
from pathlib import Path
import sys
from schedule import RTL,emit
s=RTL.read_text()
assert emit() in s
guard=s[s.index('    always_comb begin\n        rearm_ready_o'):s.index('    // Final weight')]
move=s[s.index('            if (tail_start) begin'):s.index('            expected_send<=src_valid')]
assert 'PING && (ping_i ^ primed)' in s
Path(sys.argv[1]).write_text("""module tail(input logic clk,rearm_i,page,blocking,input logic [7:0] outstanding);
"""+emit()+"""
    localparam bit PING=1,EARLY_ISSUE=1,LOCAL_FILL=1;
    logic [5:0] warm=32;
    logic started=1,primed=0,fatal_o=0;
    wire dbusy=0,start_i=0;
    wire [7:0] up=255;
    wire [7:0] src_valid[0:0];
    assign src_valid[0]=0;
    wire [7:0] rsp_valid_o=outstanding;
    wire [7:0] due[1:READBACK];
    for(genvar k=1;k<=READBACK;k++)assign due[k]=8'(blocking);
    logic rearm_ready_o;
    logic [5:0] t=0;
    wire tail_start=t==0;
    logic done=0;
    logic first_page;
"""+guard+"""
    always @(posedge clk)begin
        t<=t+1;
        if(t==0)first_page<=page;
        if(rearm_i && rearm_ready_o && t!=0) done<=1;
        if(t!=0) begin
            assert(!fatal_o && started);
            assert(warm==(t<=32 ? t-1:32));
            assert(primed!=done);
            if(warm<16)begin
                assert(primed && !rearm_ready_o);
                assert((first_page ^ primed)!=first_page);
            end
            if(rearm_ready_o)assert(warm>=16 && !blocking && outstanding==0);
            if(done) assert(warm>=17 && warm+AT_CLEAR>=20);
            cover(done && warm==17);
            cover(!done && warm==30);
        end
        if(!done || t==0) begin
"""+move+"""
        end else if(warm<32)warm<=warm+1'b1;
    end
endmodule
""")
