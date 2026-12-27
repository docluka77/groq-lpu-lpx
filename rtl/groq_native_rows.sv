// One column group of the live operand file. Sixteen tokens, sixteen
// independently writable lanes. Asynchronous read intentionally remains
// local to this register file, distinct from synchronous parameter SRAM.
module groq_native_rows #(parameter int W=32)(
    input logic clk,
    input logic [3:0] rd_i,wr_i,
    input logic [15:0] mask_i,
    input logic [16*W-1:0] data_i,
    output wire [16*W-1:0] data_o
);
    logic [16*W-1:0] rows[0:15];
    assign data_o=rows[rd_i];
    always_ff @(posedge clk) begin
        for(int j=0;j<16;j++) if(mask_i[j])
            rows[wr_i][j*W+:W]<=data_i[j*W+:W];
    end
endmodule
