// Check the actual first hop in both directions, with arbitrary source data
// and consume/overwrite masks. Initial fabric state is unconstrained.
module edge_check
    import groq_pkg::*;
(
    input logic clk, rst_n,
    input logic [NUM_SLICES-1:0][NUM_EAST_STREAMS-1:0] ei,ec,eo,
    input logic [NUM_SLICES-1:0][NUM_WEST_STREAMS-1:0] wi,wc,wo,
    input logic [NUM_SLICES-1:0][NUM_EAST_STREAMS-1:0][STREAM_WIDTH-1:0] ed,
    input logic [NUM_SLICES-1:0][NUM_WEST_STREAMS-1:0][STREAM_WIDTH-1:0] wd,
    output logic bad
);
    localparam int LAST=NUM_SLICES-1;
    wire [NUM_SLICES-1:0][NUM_EAST_STREAMS-1:0] ev;
    wire [NUM_SLICES-1:0][NUM_WEST_STREAMS-1:0] wv;
    wire [NUM_SLICES-1:0][NUM_EAST_STREAMS-1:0][STREAM_WIDTH-1:0] east;
    wire [NUM_SLICES-1:0][NUM_WEST_STREAMS-1:0][STREAM_WIDTH-1:0] west;
    groq_stream_fabric dut(.clk(clk),.rst_n(rst_n),
       .east_inject_en_i(ei),.east_overwrite_allow_i(eo),.east_consume_en_i(ec),
       .east_inject_data_i(ed),.stream_valid_east_o(ev),.stream_data_east_o(east),
       .west_inject_en_i(wi),.west_overwrite_allow_i(wo),.west_consume_en_i(wc),
       .west_inject_data_i(wd),.stream_valid_west_o(wv),.stream_data_west_o(west),
       .collision_fault_east_o(),.collision_fault_west_o(),.collision_fault_o(),
       .collision_sticky_o(),.gated_hop_count_o());
    logic [NUM_EAST_STREAMS-1:0] e_sent;
    logic [NUM_WEST_STREAMS-1:0] w_sent;
    logic [NUM_EAST_STREAMS-1:0][STREAM_WIDTH-1:0] e_word;
    logic [NUM_WEST_STREAMS-1:0][STREAM_WIDTH-1:0] w_word;
    always_ff @(posedge clk) begin
        e_sent<=ei[0]; w_sent<=wi[LAST];
        e_word<=ed[0]; w_word<=wd[LAST];
    end
    always_comb begin
        bad=|{ev[0],wv[LAST],east[0],west[LAST]} ||
            ev[1]!=e_sent || wv[LAST-1]!=w_sent;
        for(int i=0;i<NUM_EAST_STREAMS;i++)
            if(e_sent[i] && east[1][i]!=e_word[i]) bad=1;
        for(int i=0;i<NUM_WEST_STREAMS;i++)
            if(w_sent[i] && west[LAST-1][i]!=w_word[i]) bad=1;
    end
endmodule
