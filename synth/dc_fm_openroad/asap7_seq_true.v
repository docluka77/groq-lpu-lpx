// Pure behavioral RTL models matching exact official ASAP7 7nm RVT SEQ Liberty & altos_dff_sr_0 UDP semantics
// for Synopsys Formality Cross-Tool 7nm LEC (where legacy Liberate UDPs are ignored by Formality):
//   RESETN=0 -> QN=1 (q_int=0); SETN=0 -> QN=0 (q_int=1, SETN has priority on simultaneous 0); posedge CLK -> QN=~D (q_int=D)

module DFFHQNx1_ASAP7_75t_R (QN, D, CLK);
  output wire QN;
  input D, CLK;
  reg q_int;
  always @(posedge CLK) q_int <= D;
  assign QN = ~q_int;
endmodule

module DFFHQNx2_ASAP7_75t_R (QN, D, CLK);
  output wire QN;
  input D, CLK;
  reg q_int;
  always @(posedge CLK) q_int <= D;
  assign QN = ~q_int;
endmodule

module DFFHQNx3_ASAP7_75t_R (QN, D, CLK);
  output wire QN;
  input D, CLK;
  reg q_int;
  always @(posedge CLK) q_int <= D;
  assign QN = ~q_int;
endmodule

module DFFASRHQNx1_ASAP7_75t_R (QN, D, CLK, RESETN, SETN);
  output wire QN;
  input D, CLK, RESETN, SETN;
  reg q_int;
  always @(posedge CLK or negedge RESETN or negedge SETN) begin
    if (!SETN)        q_int <= 1'b1;
    else if (!RESETN) q_int <= 1'b0;
    else              q_int <= D;
  end
  assign QN = ~q_int;
endmodule
