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
  parameter int P_ADDR_W     = (P_DEPTH > 1) ? $clog2(P_DEPTH) : 1,
  parameter bit P_PC_ROW     = 1'b0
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
  output logic [P_NUM_SLICES-1:0]                                pc_oob_o,
  input  logic [P_NUM_SLICES-1:0][7:0]                           pc_row_i
);

  if (!P_PC_ROW || P_DEPTH != 8 || P_ADDR_W != 3) begin : gen_unused_row
    wire _unused_row = &{1'b0, pc_row_i};
  end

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

  // The eight-entry LPX store shares a full PC row decode across the
  // instruction bits. A one-hot parallel mux also preserves the selected
  // four-state word. No hit, including an unknown PC, selects slice HALT.
  if (P_DEPTH == 8 && P_ADDR_W == 3) begin : gen_predecode
    for (genvar s = 0; s < P_NUM_SLICES; s++) begin : gen_fetch
      (* keep = "true" *) logic [7:0] row_hit;
      always_comb begin
        // The ICU registers this one-hot code on the PC update edge.
        // Keep bounds reporting on the full PC, independent of the data mux.
        if (P_PC_ROW) begin
          row_hit = pc_row_i[s];
        end else begin
          for (int a = 0; a < 8; a++)
            row_hit[a] = (pc_slice_i[s] == 16'(a));
        end
        if (pc_slice_i[s] < 16'd8) pc_oob_o[s] = 1'b0;
        else                       pc_oob_o[s] = 1'b1;
        unique case (1'b1)
          row_hit[0]: bundle_o[s] = mem[s][0];
          row_hit[1]: bundle_o[s] = mem[s][1];
          row_hit[2]: bundle_o[s] = mem[s][2];
          row_hit[3]: bundle_o[s] = mem[s][3];
          row_hit[4]: bundle_o[s] = mem[s][4];
          row_hit[5]: bundle_o[s] = mem[s][5];
          row_hit[6]: bundle_o[s] = mem[s][6];
          row_hit[7]: bundle_o[s] = mem[s][7];
          default: bundle_o[s] = make_halt_instr(4'(s));
        endcase
      end
    end
  end else begin : gen_indexed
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
  end

endmodule : groq_lpu_imem

`endif // GROQ_LPU_IMEM_SV
