// Same-cycle telemetry for one 16-lane INT8 MXM. The stream fabric holds
// old payloads on invalid hops. Count those bytes too, independent of EXEC.
// Keep both byte detection and the adder tree off the instruction/SID path.
`ifndef GROQ_MXM_ZERO_SELECT_SV
`define GROQ_MXM_ZERO_SELECT_SV
module groq_mxm_zero_select #(
  parameter int P_EAST = 16,
  parameter int P_WEST = 16
) (
  input  logic [P_EAST-1:0][127:0] east_i,
  input  logic [P_WEST-1:0][127:0] west_i,
  input  logic [4:0]               sid_i,
  input  logic                     issue_i,
  output logic [4:0]               zeros_o
);
  function automatic logic [4:0] zero_bytes(input logic [127:0] data);
    logic [15:0] z;
    logic [7:0][1:0] pairs;
    logic [3:0][2:0] quads;
    logic [1:0][3:0] halves;
    z = '0;
    for (int r = 0; r < 16; r++)
      if (data[8*r +: 8] == 8'h00) z[r] = 1'b1;
    for (int r = 0; r < 8; r++) pairs[r] = {1'b0, z[2*r]} + {1'b0, z[2*r+1]};
    for (int r = 0; r < 4; r++) quads[r] = {1'b0, pairs[2*r]} + {1'b0, pairs[2*r+1]};
    for (int r = 0; r < 2; r++) halves[r] = {1'b0, quads[2*r]} + {1'b0, quads[2*r+1]};
    return {1'b0, halves[0]} + {1'b0, halves[1]};
  endfunction

  logic [P_EAST-1:0][4:0] east;
  logic [P_WEST-1:0][4:0] west;
  for (genvar k = 0; k < P_EAST; k++) begin : gen_east
    assign east[k] = zero_bytes(east_i[k]);
  end
  for (genvar k = 0; k < P_WEST; k++) begin : gen_west
    assign west[k] = zero_bytes(west_i[k]);
  end

  logic [4:0] selected;
  logic hit;
  always_comb begin
    selected = '0;
    hit = 1'b0;
    for (int k = 0; k < P_EAST; k++) begin
      if (!sid_i[4] && sid_i[3:0] == 4'(k)) begin
        selected |= east[k];
        hit = 1'b1;
      end
    end
    for (int k = 0; k < P_WEST; k++) begin
      if (sid_i[4] && sid_i[3:0] == 4'(k)) begin
        selected |= west[k];
        hit = 1'b1;
      end
    end
    // The masked idle instruction observes east 0. An unmapped SID
    // selects an all-zero vector in reduced stream configurations.
    zeros_o = issue_i ? (hit ? selected : 5'd16) : east[0];
  end
endmodule
`endif
