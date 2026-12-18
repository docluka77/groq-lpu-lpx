// =============================================================================
// File: rtl/groq_lpu_imem.sv
// Project: Groq LPU / NVIDIA Groq 3 LPX Tensor Streaming Processor (TSP)
// Description: Addressable Per-Slice Instruction Memory (IMEM) Array for one
//              Groq LPU chip (8 independent slice memories indexed by each
//              slice's deterministic PC from groq_icu_slice).
//              Supports host/DMA sequential loading while ICU is disabled,
//              zero-cycle combinational read aligned to groq_icu_slice fetch
//              timing, and out-of-bounds PC safety clamping to ICU_HALT.
// =============================================================================
`ifndef GROQ_LPU_IMEM_SV
`define GROQ_LPU_IMEM_SV

`include "groq_pkg.sv"

module groq_lpu_imem #(
  parameter int P_NUM_SLICES = groq_pkg::NUM_SLICES,
  parameter int P_DEPTH      = 256,
  parameter int P_ADDR_W     = (P_DEPTH > 1) ? $clog2(P_DEPTH) : 1
) (
  input  logic                                                   clk,
  input  logic                                                   rst_n,

  // Host/DMA Instruction Load Port
  input  logic                                                   wr_en_i,
  input  logic [2:0]                                             wr_slice_i,
  input  logic [P_ADDR_W-1:0]                                    wr_addr_i,
  input  logic [groq_pkg::VLIW_INSTR_BITS-1:0]                   wr_data_i,

  // Per-Slice ICU PC Fetch Interface (from groq_lpu_top)
  input  logic [P_NUM_SLICES-1:0][15:0]                          pc_slice_i,
  output logic [P_NUM_SLICES-1:0][groq_pkg::VLIW_INSTR_BITS-1:0] bundle_o,
  output logic [P_NUM_SLICES-1:0]                                pc_oob_o
);

  logic [groq_pkg::VLIW_INSTR_BITS-1:0] mem [0:P_NUM_SLICES-1][0:P_DEPTH-1];

  function automatic logic [groq_pkg::VLIW_INSTR_BITS-1:0] make_halt_instr(input logic [3:0] sl);
    groq_pkg::groq_vliw_instr_t ins;
    begin
      ins = '0;
      ins.target_slice = sl;
      ins.icu_op       = groq_pkg::ICU_HALT;
      make_halt_instr  = ins;
    end
  endfunction

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int s = 0; s < P_NUM_SLICES; s++) begin
        for (int a = 0; a < P_DEPTH; a++) begin
          mem[s][a] <= '0;
        end
      end
    end else if (wr_en_i) begin
      mem[wr_slice_i][wr_addr_i] <= wr_data_i;
    end
  end

  always_comb begin
    for (int s = 0; s < P_NUM_SLICES; s++) begin
      if (pc_slice_i[s] < 16'(P_DEPTH)) begin
        pc_oob_o[s] = 1'b0;
        bundle_o[s] = mem[s][pc_slice_i[s][P_ADDR_W-1:0]];
      end else begin
        pc_oob_o[s] = 1'b1;
        bundle_o[s] = make_halt_instr(4'(s));
      end
    end
  end

endmodule : groq_lpu_imem

`endif // GROQ_LPU_IMEM_SV
