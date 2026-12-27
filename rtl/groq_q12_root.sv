// Restoring floor square root. Each registered stage consumes four pairs.
module groq_q12_root(
    input logic clk,rst_n,valid_i,
    input logic [63:0] radicand_i,
    output logic valid_o,
    output logic [31:0] result_o
);
    typedef struct packed {
        logic [63:0] bits_left;
        logic [33:0] rem;
        logic [31:0] root;
    } step_t;
    function automatic step_t advance(input step_t s);
        step_t v;
        logic [33:0] trial;
        v=s;
        for(int i=0;i<4;i++) begin
            v.rem={v.rem[31:0],v.bits_left[63:62]};
            v.bits_left=v.bits_left<<2;
            trial={v.root,2'b01};
            if(v.rem>=trial) begin
                v.rem=v.rem-trial;
                v.root={v.root[30:0],1'b1};
            end else v.root=v.root<<1;
        end
        return v;
    endfunction
    step_t pipe[0:8];
    logic [8:0] live;
    assign live[0]=valid_i;
    assign pipe[0]={radicand_i,66'd0};
    for(genvar i=1;i<=8;i++) begin : digit
        always_ff @(posedge clk or negedge rst_n)
            if(!rst_n) live[i]<=0;
            else live[i]<=live[i-1];
        always_ff @(posedge clk) if(live[i-1]) pipe[i]<=advance(pipe[i-1]);
    end
    assign valid_o=live[8];
    assign result_o=pipe[8].root;
endmodule
