// Timing and layout are provided separately via Liberty and LEF.
// No behavior is assumed at a macro output by the equivalence check.
(* blackbox *)
module fakeram7_2048x39(
    output wire [38:0] rd_out,
    input wire [10:0] addr_in,
    input wire we_in,
    input wire [38:0] wd_in,
    input wire clk,ce_in
);
endmodule
