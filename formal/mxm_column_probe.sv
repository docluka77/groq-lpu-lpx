// Timing experiment only. No dependency from production RTL.
// For a signed 20-bit delta, the upper-word correction is carry - sign.
module split_acc_add (
  input  logic [31:0] acc,
  input  logic [19:0] delta,
  output logic [31:0] sum
);
  logic carry;
  logic [11:0] hi, inc, dec;
  assign {carry,sum[19:0]} = {1'b0,acc[19:0]} + {1'b0,delta};
  assign hi = acc[31:20];
  assign inc = hi + 12'd1;
  assign dec = hi - 12'd1;
  assign sum[31:20] = (carry && !delta[19]) ? inc :
                       (!carry && delta[19]) ? dec : hi;
endmodule

module check_acc_add(input logic [31:0] acc, input logic [19:0] delta, output logic diff);
  logic [31:0] split;
  split_acc_add test_add(acc, delta, split);
  assign diff = split != (acc + {{12{delta[19]}},delta});
endmodule

// Use the real multiply/registered-product/reduction column. Preserve
// clear > preload > execute > hold, including asynchronous reset.
module mxm_column_probe #(parameter bit SPLIT = 0) (
  input logic clk, rst_n, clear, preload, exec_en,
  input logic [127:0] act, wt,
  input logic [31:0] preload_data,
  output logic [31:0] acc
);
  logic signed [19:0] delta;
  logic [31:0] sum;
  groq_mxm_col_int8 column(clk, act, wt, delta);
  if (SPLIT) begin : gen_split
    split_acc_add test_add(acc, delta, sum);
  end else begin : gen_direct
    assign sum = acc + {{12{delta[19]}},delta};
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) acc <= '0;
    else if (clear) acc <= '0;
    else if (preload) acc <= preload_data;
    else if (exec_en) acc <= sum;
  end
endmodule
