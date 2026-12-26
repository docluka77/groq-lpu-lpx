// Independent scalar model. Resolve SID first, count the selected bytes last.
// Exercise both a full fabric and holes on opposite sides of a small fabric.
module mxm_zero_ref #(
  parameter int E = 16, W = 16
) (
  input logic [E-1:0][127:0] east_i,
  input logic [W-1:0][127:0] west_i,
  input logic [4:0] sid_i,
  input logic issue_i,
  output logic [4:0] zeros_o
);
  logic [127:0] payload;
  always_comb begin
    payload = '0;
    if (!issue_i) payload = east_i[0];
    else if (sid_i[4]) begin
      if ({1'b0,sid_i[3:0]} < 5'(W)) payload = west_i[sid_i[3:0]];
    end else if ({1'b0,sid_i[3:0]} < 5'(E)) payload = east_i[sid_i[3:0]];
    zeros_o = '0;
    for (int i = 0; i < 16; i++)
      if (payload[8*i +: 8] == 0) zeros_o = zeros_o + 1'b1;
  end
endmodule

module compare_mxm_zero (
  input logic [15:0][127:0] east_i, west_i,
  input logic [4:0] sid_i,
  input logic issue_i,
  output logic diff
);
  logic [4:0] ref_full, rtl_full, ref_small, rtl_small;
  mxm_zero_ref ref16 (east_i, west_i, sid_i, issue_i, ref_full);
  groq_mxm_zero_select dut16 (east_i, west_i, sid_i, issue_i, rtl_full);
  mxm_zero_ref #(.E(3), .W(5)) ref3x5
    (east_i[2:0], west_i[4:0], sid_i, issue_i, ref_small);
  groq_mxm_zero_select #(.P_EAST(3), .P_WEST(5)) dut3x5
    (east_i[2:0], west_i[4:0], sid_i, issue_i, rtl_small);
  assign diff = (ref_full != rtl_full) || (ref_small != rtl_small);
endmodule
