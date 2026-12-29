// All data, control, reset and initial state are unconstrained.
// Check every east ingress bit of slice 0 and west ingress bit of slice 7.
module native_fabric_edges (
  input logic clk, rst_n,
  input logic [7:0][15:0] east_inject_en_i, east_overwrite_allow_i, east_consume_en_i,
  input logic [7:0][15:0] west_inject_en_i, west_overwrite_allow_i, west_consume_en_i,
  input logic [7:0][15:0][127:0] east_inject_data_i, west_inject_data_i,
  output wire [4127:0] ingress
);
  wire [7:0][15:0] ev, wv;
  wire [7:0][15:0][127:0] ed, wd;
  groq_stream_fabric #(.P_NUM_SLICES(8), .P_NUM_EAST_STREAMS(16),
                       .P_NUM_WEST_STREAMS(16), .P_STREAM_WIDTH(128)) u_fabric (
    .clk, .rst_n, .east_inject_en_i, .east_overwrite_allow_i,
    .east_consume_en_i, .east_inject_data_i, .west_inject_en_i,
    .west_overwrite_allow_i, .west_consume_en_i, .west_inject_data_i,
    .stream_valid_east_o(ev), .stream_valid_west_o(wv),
    .stream_data_east_o(ed), .stream_data_west_o(wd),
    .collision_fault_east_o(), .collision_fault_west_o(),
    .collision_fault_o(), .collision_sticky_o(), .gated_hop_count_o()
  );
  assign ingress = {ev[0], ed[0], wv[7], wd[7]};
endmodule
