// One arbitrary step of the signed reduction. At k=0 only a zero prefix
// is admitted. For every k=0..15, prove equality of the two additions
// and preserve the range needed by the following step.
module dot_reduction_step(
  input wire [3:0] k,
  input wire signed [31:0] prefix,
  input wire signed [24:0] lane,
  output wire bad
);
  localparam logic signed [31:0] MIN_LANE = -32'sd16777216;
  localparam logic signed [31:0] MAX_LANE =  32'sd16777215;
  wire signed [31:0] count = {28'd0, k};
  wire signed [31:0] low = count * MIN_LANE;
  wire signed [31:0] high = count * MAX_LANE;
  wire signed [31:0] wide_lane = 32'(lane);
  wire signed [31:0] full_sum = prefix + wide_lane;
  wire signed [28:0] reduced = 29'(prefix) + 29'(wide_lane);
  wire signed [31:0] extended = 32'(reduced);
  assign bad = (prefix >= low && prefix <= high) &&
               ((extended != full_sum) || (full_sum < low + MIN_LANE) ||
                (full_sum > high + MAX_LANE));
endmodule
