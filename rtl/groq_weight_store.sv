// Eight parallel 128-bit shards, 131 tiles of 16 rows each.
// Tiles 0..23 relocate one shard into bank 8. Tiles 128..130 use
// the resulting holes, so all eight reads still fit one 1P cycle.
module groq_weight_map(
    input logic [7:0] tile,
    input logic [2:0] shard,
    output logic [3:0] bank,
    output logic [6:0] slot
);
    assign bank=(tile<24 && tile[2:0]==shard) ? 8 : {1'b0,shard};
    assign slot=tile[7] ? {2'b0,tile[1:0],shard} : tile[6:0];
endmodule

module groq_weight_store(
    input logic clk,write_i,read_i,
    input logic [7:0] tile_i,
    input logic [3:0] row_i,
    input logic [2:0] shard_i,
    input logic [127:0] data_i,
    output logic [7:0][127:0] data_o
);
    logic [8:0][127:0] q;
    logic [7:0] spare_q;
    logic [3:0] wr_bank;
    logic [6:0] wr_slot;
    groq_weight_map write_map(tile_i,shard_i,wr_bank,wr_slot);
    for(genvar s=0;s<9;s++) begin : bank
        wire [6:0] slot;
        wire [3:0] index;
        groq_weight_map read_map(tile_i,3'(s),index,slot);
        wire we=write_i && wr_bank==s;
        wire re=read_i && (s==8 ? tile_i<24 : index!=8);
        wire [6:0] addr=write_i ? wr_slot : s==8 ? tile_i[6:0] : slot;
        if(s<8) begin : route
            always_ff @(posedge clk) if(read_i) spare_q[s]<=index==8;
            assign data_o[s]=spare_q[s] ? q[8] : q[s];
        end
        for(genvar half=0;half<2;half++) begin : ram
            RM_IHPSG13_1P_2048x64_c2_bm_bist mem(
                .A_CLK(clk),.A_MEN(we||re),.A_REN(re),.A_WEN(we),
                .A_ADDR({addr,row_i}),.A_DLY(1'b1),.A_BM('1),
                .A_DIN(data_i[64*half+:64]),.A_DOUT(q[s][64*half+:64]),
                .A_BIST_CLK(1'b0),.A_BIST_EN(1'b0),.A_BIST_MEN(1'b0),
                .A_BIST_WEN(1'b0),.A_BIST_REN(1'b0),.A_BIST_ADDR('0),
                .A_BIST_DIN('0),.A_BIST_BM('0));
        end
    end
endmodule
