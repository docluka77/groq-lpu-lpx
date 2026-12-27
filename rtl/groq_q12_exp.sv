// Shift a Q24 attention score gap to the Q5 exp-table domain. Clamp
// the gap before multiplication because all bins >= 512 have zero mass.
module groq_q12_exp(
    input logic clk,rst_n,valid_i,masked_i,
    input logic signed [63:0] maximum_i,score_i,
    output logic valid_o,zero_o,
    output logic [8:0] index_o,
    output wire [8:0] lookup_o,
    output wire lookup_valid_o
);
    wire [63:0] gap=maximum_i-score_i;
    logic [29:0] delta;
    logic skip,v;
    wire [10:0] bin_id=11'((45'(delta)*15'd11585+45'd8589934592)>>34);
    assign lookup_o=bin_id[8:0];
    assign lookup_valid_o=v;
    always_ff @(posedge clk or negedge rst_n)
        if(!rst_n) begin v<=0;valid_o<=0;end
        else begin v<=valid_i;valid_o<=v;end
    always_ff @(posedge clk) begin
        if(valid_i) begin
            delta<=gap[29:0];
            skip<=masked_i || |gap[63:30];
        end
        if(v) begin
            index_o<=bin_id[8:0];
            zero_o<=skip || |bin_id[10:9];
        end
    end
endmodule
