`include "groq_banked_sram.sv"
// Physical image in 128b words. Eight lanes per line. Weights, scales,
// RMS gains, RoPE and embeddings share the port by issue class. The two
// nonlinear tables are broadcast on write and indexed per lane on read.
module groq_native_params(
    input logic clk,we_i,
    input logic [14:0] addr_i,
    input logic [127:0] data_i,
    input logic rd_i,
    input logic [11:0] line_i,
    input logic dma_i,
    input logic [3:0] beat_i,
    input logic lut_i,
    input logic [15:0][10:0] index_i,
    output wire [1023:0] line_o,
    output wire [15:0][31:0] lut_o
);
    wire table_wr=we_i && addr_i>=24576;
    for(genvar k=0;k<8;k++) begin : stripe
        wire wr=we_i && !table_wr && addr_i[2:0]==$unsigned(3'(k));
        // At beat 7 fetch the upper half for lanes 0..6. Keep lane 7
        // on its lower word through any stall, switching only at beat 8.
        wire upper=beat_i[3] || (k!=7 && beat_i==7);
        wire [11:0] row=dma_i ? {line_i[11:1],upper} : line_i;
        groq_banked_sram #(.W(128),.AW(12)) bank(.clk(clk),.we_i(wr),
            .en_i(wr || rd_i),.addr_i(wr ? addr_i[14:3] : row),
            .data_i(data_i),.data_o(line_o[128*k+:128]));
    end
    for(genvar j=0;j<16;j++) begin : replica
        groq_banked_sram #(.W(32),.AW(11)) bank(.clk(clk),.we_i(table_wr),
            .en_i(table_wr || lut_i),.addr_i(table_wr ? addr_i[10:0] : index_i[j]),
            .data_i(data_i[31:0]),.data_o(lut_o[j]));
    end
endmodule
