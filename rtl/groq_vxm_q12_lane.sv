// Signed Q12 VXM lane. Two registered stages. For RoPE the second
// product uses the adjacent SXM lane with a signed sine coefficient.
// SWIGLU rounds the sigmoid product before multiplying by Up.
module groq_vxm_q12_lane(
    input logic clk,rst_n,valid_i,
    input logic [3:0] op_i,
    input logic signed [31:0] a_i,b_i,c_i,d_i,
    output logic valid_o,
    output logic signed [63:0] data_o
);
    import groq_pkg::*;
    typedef logic signed [63:0] wide;
    function automatic wide round_shift(input wide v,input int n);
        wide bias;
        bias=64'sd1<<(n-1);
        return v<0 ? -((-v+bias)>>>n) : (v+bias)>>>n;
    endfunction
    logic v;
    logic [3:0] op;
    wide p,q,add;
    logic signed [31:0] up;
    always_ff @(posedge clk or negedge rst_n)
        if(!rst_n) begin v<=0;valid_o<=0;end
        else begin v<=valid_i;valid_o<=v;end
    always_ff @(posedge clk) begin
        if(valid_i) begin
            op<=op_i;
            p<=a_i*b_i;
            q<=c_i*d_i;
            up<=c_i;
            add<=wide'(a_i)+wide'(b_i);
        end
        if(v) begin
            case(op)
                VXM_VADD: data_o<=add;
                VXM_VFMA: data_o<=round_shift(p+q,15);
                VXM_SWIGLU: data_o<=round_shift(wide'(32'(round_shift(p,16)))*wide'(up),12);
                default: data_o<=p;
            endcase
        end
    end
endmodule
