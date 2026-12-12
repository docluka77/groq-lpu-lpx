// One bit of a 2,096 x 128 asynchronous shard in groq_decode_batch.
// Do not multiply the entire area by 1,024: the decode can be shared.
module weight_column(input logic clk,we,input logic d,input logic [11:0] wa,ra,
                     output logic q);
    logic mem[0:2095];
    always_ff @(posedge clk) if(we) mem[wa]<=d;
    assign q=mem[ra];
endmodule
