// Lossless 64x512 tied-head reduction from eight independent MEM_E ports.
// Chips 0..3 and 4..7 each compute four K=16 shards of 16 output lanes.
// Destination (source+1)%8. Host issues 3 planes per row, rows per tile,
// 16 tiles per batch. A pair of 16-lane results retires atomically.
// The three bytes suffice because |dot16| <= 262144. Output logits
// have one common scale within a row. Equal scores prefer lower IDs.
module groq_head_reduce #(parameter int ROWS=16, parameter bit DYNAMIC=0) (
    input logic clk, rst_n,
    input logic [7:0] valid_i,
    output logic [7:0] ready_o,
    input logic [7:0][2:0] src_i,
    input logic [7:0][31:0] tag_i,
    input logic [7:0][127:0] data_i,
    output logic valid_o,
    input logic ready_i,
    output logic [3:0] tile_o,
    output logic [6:0] row_o,
    output logic [31:0][31:0] logits_o,
    output logic [8:0] top1_o,
    output logic fault_o,
    input logic single_i
);
`ifndef SYNTHESIS
    if (ROWS<1 || ROWS>128) initial $fatal(1,"unsupported head batch");
`endif
    logic [1:0] plane;
    logic [7:0][127:0] low, middle;
    localparam int ROW_W   = (ROWS > 1) ? $clog2(ROWS) : 1;
    localparam int ROW_CAP = 1 << ROW_W;
    wire [ROW_W-1:0] row_idx = (ROWS == 1) ? 1'b0 : row_o[ROW_W-1:0];
    // Exact 26-bit signed arithmetic: sum of four 24-bit signed shards fits in [-2^25, 2^25-4].
    logic signed [25:0] best[ROW_CAP];
    logic [8:0] id[ROW_CAP];
    logic signed [25:0] next_best;
    logic mismatch;
    wire [31:0] expected_tag={19'd0,tile_o,row_o,plane};
    always_comb begin
        mismatch=0;
        for(int s=0;s<8;s++)
            if(valid_i[(s+1)%8] && (src_i[(s+1)%8]!=3'(s) || tag_i[(s+1)%8]!=expected_tag))
                mismatch=1;
    end
    wire complete=(&valid_i) && !fault_o && !mismatch;
    assign valid_o=complete && plane==2;
    assign ready_o={8{complete && (plane!=2 || ready_i)}};
    logic signed [25:0] sum26[32];
    for(genvar i=0;i<32;i++) begin : lane
        logic signed [25:0] partial[4];
        for(genvar k=0;k<4;k++) begin : shard
            localparam int D=(4*(i/16)+1+k)%8, B=8*(i%16);
            wire signed [23:0] raw={data_i[D][B+:8],middle[D][B+:8],low[D][B+:8]};
            assign partial[k]={{2{raw[23]}},raw};
        end
        assign sum26[i]=(partial[0]+partial[1])+(partial[2]+partial[3]);
        assign logits_o[i]={{6{sum26[i][25]}},sum26[i]};
    end
    // Pairwise max tree, with the older candidate on the left.
    logic signed [25:0] score[1:63];
    logic [4:0] column[1:63];
    for(genvar j=0;j<32;j++) begin : leaf
        assign score[32+j]=sum26[j];
        assign column[32+j]=5'(j);
    end
    for(genvar j=1;j<32;j++) begin : pair
        wire left_wins=score[2*j]>=score[2*j+1];
        assign score[j]=left_wins ? score[2*j] : score[2*j+1];
        assign column[j]=left_wins ? column[2*j] : column[2*j+1];
    end
    always_comb begin
        next_best=score[1];top1_o={tile_o,column[1]};
        if(tile_o!=0 && best[row_idx]>=score[1]) begin
            next_best=best[row_idx];top1_o=id[row_idx];
        end
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin tile_o<=0;row_o<=0;plane<=0;fault_o<=0;end
        else begin
            if(mismatch) fault_o<=1;
            if(&ready_o) begin
                case(plane)
                    0:begin low<=data_i;plane<=1;end
                    1:begin middle<=data_i;plane<=2;end
                    default:begin
                        plane<=0;
                        best[row_idx]<=next_best;
                        id[row_idx]<=top1_o;
                        if((DYNAMIC && single_i) || row_o==7'(ROWS-1)) begin row_o<=0;tile_o<=tile_o+1'b1;end
                        else row_o<=row_o+1'b1;
                    end
                endcase
            end
        end
    end
endmodule
