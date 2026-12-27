// One signed rounded quotient per clock. Eight registered radix-16 steps.
// Contract: unsigned nonzero denominator, signed 32-bit result. A zero
// denominator or out-of-range result raises fault on the corresponding beat.
module groq_q12_div(
    input logic clk,rst_n,valid_i,
    input logic signed [63:0] num_i,
    input logic [31:0] den_i,
    output logic valid_o,fault_o,
    output logic signed [31:0] result_o
);
    typedef struct packed {
        logic negative,overflow;
        logic [31:0] den,rem,q;
    } step_t;
    function automatic step_t advance(input step_t s);
        step_t v;
        logic [32:0] trial;
        v=s;
        for(int i=0;i<4;i++) begin
            trial={v.rem,v.q[31]}-{1'b0,v.den};
            v.rem=trial[32] ? {v.rem[30:0],v.q[31]} : trial[31:0];
            v.q={v.q[30:0],!trial[32]};
        end
        return v;
    endfunction
    step_t pipe[0:8];
    logic [8:0] live;
    wire [63:0] rounded=(num_i[63] ? -$unsigned(num_i) : $unsigned(num_i))+{33'd0,den_i[31:1]};
    assign live[0]=valid_i;
    assign pipe[0]={num_i[63],rounded[63:32]>=den_i,den_i,rounded};
    for(genvar i=1;i<=8;i++) begin : digit
        always_ff @(posedge clk or negedge rst_n)
            if(!rst_n) live[i]<=0;
            else live[i]<=live[i-1];
        always_ff @(posedge clk) if(live[i-1]) pipe[i]<=advance(pipe[i-1]);
    end
    assign valid_o=live[8];
    assign fault_o=live[8] && (pipe[8].overflow ||
        pipe[8].q>(pipe[8].negative ? 32'h80000000 : 32'h7fffffff));
    assign result_o=pipe[8].negative ? -$signed(pipe[8].q) : $signed(pipe[8].q);
endmodule
