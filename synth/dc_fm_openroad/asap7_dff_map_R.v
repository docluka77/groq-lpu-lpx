// Silicon-exact ASAP7 7nm RVT DFF techmap for Yosys (fixes Yosys 0.53+81 dfflibmap RESETN/SETN swap on DFFASRHQNx1).
// Uses structural $_NOT_ primitives so ABC absorbs/maps all inversions cleanly with zero behavioral `assign ~` for OpenROAD.
// Verified against official ASAP7 asap7sc7p5t_SEQ_RVT_TT_220101.v (altos_dff_sr_0 UDP) in VCS GLS and Synopsys Formality:
//   DFFASRHQNx1_ASAP7_75t_R: RESETN=0 -> QN=1 (Q=~QN=0), SETN=0 -> QN=0 (Q=~QN=1), posedge CLK -> QN=~D (Q=D)
//   DFFHQNx1_ASAP7_75t_R:    posedge CLK -> QN=~D (Q=D)

module \$_DFF_P_ (input D, C, output Q);
  wire _qn;
  DFFHQNx1_ASAP7_75t_R _TECHMAP_REPLACE_ (.CLK(C), .D(D), .QN(_qn));
  \$_NOT_ _inv_q (.A(_qn), .Y(Q));
endmodule

module \$_DFF_PN0_ (input D, C, R, output Q);
  wire _qn;
  DFFASRHQNx1_ASAP7_75t_R _TECHMAP_REPLACE_ (.CLK(C), .D(D), .RESETN(R), .SETN(1'b1), .QN(_qn));
  \$_NOT_ _inv_q (.A(_qn), .Y(Q));
endmodule

module \$_DFF_PN1_ (input D, C, R, output Q);
  wire _qn;
  DFFASRHQNx1_ASAP7_75t_R _TECHMAP_REPLACE_ (.CLK(C), .D(D), .RESETN(1'b1), .SETN(R), .QN(_qn));
  \$_NOT_ _inv_q (.A(_qn), .Y(Q));
endmodule

module \$_DFF_PP0_ (input D, C, R, output Q);
  wire _qn, _rn;
  \$_NOT_ _inv_r (.A(R), .Y(_rn));
  DFFASRHQNx1_ASAP7_75t_R _TECHMAP_REPLACE_ (.CLK(C), .D(D), .RESETN(_rn), .SETN(1'b1), .QN(_qn));
  \$_NOT_ _inv_q (.A(_qn), .Y(Q));
endmodule

module \$_DFF_PP1_ (input D, C, R, output Q);
  wire _qn, _rn;
  \$_NOT_ _inv_r (.A(R), .Y(_rn));
  DFFASRHQNx1_ASAP7_75t_R _TECHMAP_REPLACE_ (.CLK(C), .D(D), .RESETN(1'b1), .SETN(_rn), .QN(_qn));
  \$_NOT_ _inv_q (.A(_qn), .Y(Q));
endmodule
