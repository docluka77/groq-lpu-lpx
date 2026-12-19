// Formal BMC Wrapper for groq_fwht16_bf16_rotator (with async2sync reset initialization)
`include "groq_fwht16_bf16_rotator.sv"

module fwht16_formal_wrap (
  input  logic         clk,
  input  logic         rst_n,
  input  logic         valid_i,
  input  logic         bypass_i,
  input  logic [127:0] bf16_in_lo_i,
  input  logic [127:0] bf16_in_hi_i,
  output logic         valid_o,
  output logic [127:0] bf16_out_lo_o,
  output logic [127:0] bf16_out_hi_o,
  output logic [7:0]   in_emax_o,
  output logic         nan_inf_bypass_o
);
  logic [1:0] f_cycle = 2'd0;
  always_ff @(posedge clk) begin
    if (f_cycle != 2'd3) f_cycle <= f_cycle + 2'd1;
  end
  always_comb begin
    if (f_cycle == 2'd0) assume (!rst_n);
    else                 assume (rst_n);
  end

  groq_fwht16_bf16_rotator u_dut (
    .clk              (clk),
    .rst_n            (rst_n),
    .valid_i          (valid_i),
    .bypass_i         (bypass_i),
    .bf16_in_lo_i     (bf16_in_lo_i),
    .bf16_in_hi_i     (bf16_in_hi_i),
    .valid_o          (valid_o),
    .bf16_out_lo_o    (bf16_out_lo_o),
    .bf16_out_hi_o    (bf16_out_hi_o),
    .in_emax_o        (in_emax_o),
    .nan_inf_bypass_o (nan_inf_bypass_o)
  );
endmodule
