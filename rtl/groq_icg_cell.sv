// =============================================================================
// File: rtl/groq_icg_cell.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Commercial Glitch-Free Integrated Clock Gating (ICG) Cell
//              Wrapper with DFT Scan-Enable Override (scan_en_i).
//              Supports direct foundry stdcell binding via SYNTH_N45_ICG or
//              SYNTH_SG13_ICG and clean behavioral negative-latch fallback.
// =============================================================================
`ifndef GROQ_ICG_CELL_SV
`define GROQ_ICG_CELL_SV

module groq_icg_cell (
  input  logic clk_i,
  input  logic en_i,
  input  logic scan_en_i,
  output logic gclk_o
);

`ifdef SYNTH_N45_ICG
  CLKGATETST_X2 u_icg (
    .CK   (clk_i),
    .E    (en_i),
    .SE   (scan_en_i),
    .GCK  (gclk_o)
  );
`elsif SYNTH_SG13_ICG
  sg13g2_lgcp_1 u_icg (
    .CLK  (clk_i),
    .GATE (en_i | scan_en_i),
    .GCLK (gclk_o)
  );
`elsif SYNTH_ASAP7_ICG
  ICGx1_ASAP7_75t_R u_icg (
    .CLK  (clk_i),
    .ENA  (en_i),
    .SE   (scan_en_i),
    .GCLK (gclk_o)
  );
`else
  logic en_latched_q;

  always_latch begin
    if (!clk_i) begin
      en_latched_q = en_i | scan_en_i;
    end
  end

  assign gclk_o = clk_i & en_latched_q;
`endif

endmodule : groq_icg_cell

`endif // GROQ_ICG_CELL_SV
