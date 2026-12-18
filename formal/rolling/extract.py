"""Exercise the implemented mask transitions independent of tile latency."""
from pathlib import Path
import sys
s=Path('rtl/groq_decode_pool.sv').read_text()
def region(a,b):
    i=s.index(a)
    return s[i:s.index(b,i)]
head="""module check(input logic clk,rst_n,load_i,ready_i,complete,
    input logic [3:0] request_i,valid,grant_sel);
    localparam int N=4;
    localparam bit ROLLING=1,error_o=0;
    localparam int block_o=15,tile=130;
    logic [3:0] cohort,active;
    wire valid_o=|valid;
    wire [3:0] take=ready_i?valid:0;
    wire [3:0] grant_o;
    logic init=1;
    logic [3:0] accepted,live,returning;
"""
logic=region('    logic [N-1:0] draining;', '    wire [7:0] count=')
seq=region('            active<=next_active;', '            if(|take) turn')
tail="""
        end
    end
    always @(posedge clk) begin
        assume(rst_n==!init);
        init<=0;
        assume((valid & (valid-1))==0);
        assume(!(valid & ~returning));
        assume(!complete || live!=0);
        if(!rst_n) begin
            accepted<=0;live<=0;returning<=0;
        end else begin
            assert(accepted==active && live==cohort && returning==draining);
            assert(!(grant_o & accepted));
            assert(!(take & ~accepted));
            assert(!(live & returning));
            assert(!(live & ~accepted) && !(returning & ~accepted));
            assert(!load_i || !grant_o);
            accepted<=(accepted | grant_o) & ~take;
            returning<=complete ? live : returning & ~take;
            if(complete) live<=0;
            else if(!live && !returning) live<=accepted | grant_o;
            cover(|grant_o && |take && |returning);
            cover(live==15 && complete);
            cover(|live && |grant_o && complete);
        end
    end
endmodule
"""
Path(sys.argv[1]).write_text(head+logic+"""
    assign grant_o=offers & grant_sel;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin active<=0;cohort<=0;draining<=0;end
        else begin
"""+seq+tail)
