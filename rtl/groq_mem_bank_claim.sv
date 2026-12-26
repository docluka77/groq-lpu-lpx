// Per-side SRAM reservation for the current fetched MEM word.
// Decode raw fields in parallel with ICU qualification. An issued write
// reserves its bank even if the selected stream has no data this cycle.
`ifndef GROQ_MEM_BANK_CLAIM_SV
`define GROQ_MEM_BANK_CLAIM_SV
module groq_mem_bank_claim #(
  parameter int unsigned P_BANKS     = 4,
  parameter int unsigned P_BANK_ID_W = 2
) (
  input  logic [3:0]              op_i,
  input  logic [P_BANK_ID_W-1:0] primary_i,
  input  logic [P_BANK_ID_W-1:0] dual_read_i,
  input  logic [P_BANK_ID_W-1:0] dma_bank_i,
  input  logic [P_BANK_ID_W-1:0] kv_bank_i,
  input  logic                    issue_i,
  output logic                    dma_hit_o,
  output logic                    kv_hit_o
);
  function automatic logic [P_BANKS-1:0] decode(
    input logic [3:0] op,
    input logic [P_BANK_ID_W-1:0] primary,
    input logic [P_BANK_ID_W-1:0] dual_read
  );
    logic dual, rd, wr;
    logic [P_BANK_ID_W-1:0] rd_bank;
    dual = op == groq_pkg::MEM_RW_DUAL_BANK;
    rd = dual || (op == groq_pkg::MEM_READ_EAST) || (op == groq_pkg::MEM_READ_WEST);
    wr = dual || (op == groq_pkg::MEM_WRITE_EAST) || (op == groq_pkg::MEM_WRITE_WEST);
    rd_bank = dual ? dual_read : primary;
    for (int b = 0; b < P_BANKS; b++)
      decode[b] = (rd && (rd_bank == P_BANK_ID_W'(b))) ||
                  (wr && (primary == P_BANK_ID_W'(b)));
  endfunction

  logic [P_BANKS-1:0] occupied;
  always_comb begin
    case (issue_i)
      1'b0: occupied = '0;
      1'b1: occupied = decode(op_i, primary_i, dual_read_i);
      // Match the original ICU ternary merge when issue is X or Z.
      default: occupied = {P_BANKS{issue_i}} &
                          decode(issue_i ? op_i : '0, issue_i ? primary_i : '0,
                                 issue_i ? dual_read_i : '0);
    endcase
  end
  // Select after qualification to preserve unknown/out-of-range indexing.
  assign dma_hit_o = occupied[dma_bank_i];
  assign kv_hit_o  = occupied[kv_bank_i];
endmodule
`endif
