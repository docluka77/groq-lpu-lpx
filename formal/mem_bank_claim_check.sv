// Port-level miter for one MEM side. The historical side models the ICU
// output mux and per-bank equations in 0e4bb3b. The second reference uses
// ISA operand roles directly, without a decoded occupancy vector.
module mem_bank_claim_pair #(
  parameter int BANKS = 4,
  parameter int BW = $clog2(BANKS),
  parameter int AW = 3
) (
  input wire [143:0] bundle,
  input wire issue,
  input wire [BW-1:0] dma, kv,
  output wire [1:0] actual, legacy, rule_hits
);
  localparam int BASE = 56 + AW;
  groq_mem_bank_claim #(.P_BANKS(BANKS), .P_BANK_ID_W(BW)) dut (
    .op_i(bundle[135:132]), .primary_i(bundle[BASE +: BW]),
    .dual_read_i(bundle[48 +: BW]), .issue_i(issue),
    .dma_bank_i(dma), .kv_bank_i(kv),
    .dma_hit_o(actual[1]), .kv_hit_o(actual[0])
  );

  wire [143:0] issued = issue ? bundle : '0;
  wire [3:0] op = issued[135:132];
  wire dual = op == groq_pkg::MEM_RW_DUAL_BANK;
  wire rd = issue && ((op == groq_pkg::MEM_READ_EAST) ||
                      (op == groq_pkg::MEM_READ_WEST) || dual);
  wire wr = issue && ((op == groq_pkg::MEM_WRITE_EAST) ||
                      (op == groq_pkg::MEM_WRITE_WEST) || dual);
  wire [BW-1:0] rd_bank = dual ? issued[48 +: BW] : issued[BASE +: BW];
  wire [BW-1:0] wr_bank = issued[BASE +: BW];
  wire [BANKS-1:0] busy;
  for (genvar b = 0; b < BANKS; b++) begin : gen_busy
    assign busy[b] = (rd && (rd_bank == BW'(b))) || (wr && (wr_bank == BW'(b)));
  end
  assign legacy = {busy[dma], busy[kv]};

  // Defined for binary operands and in-range queries. Stream validity is
  // irrelevant to a reservation. Either operand of a dual operation claims.
  function automatic logic claim(input logic [BW-1:0] query, input logic en,
                                  input logic [143:0] instr);
    case (instr[135:132])
      4'd1, 4'd2, 4'd3, 4'd4: claim = en && (query == instr[BASE +: BW]);
      4'd7: claim = en && ((query == instr[BASE +: BW]) || (query == instr[48 +: BW]));
      default: claim = 1'b0;
    endcase
  endfunction
  assign rule_hits = {claim(dma, issue, bundle), claim(kv, issue, bundle)};
endmodule

`ifndef MEM_BANK_CLAIM_VCS
// No assumptions. Every encoded query is legal for these power-of-two
// configurations. The 8-bank case checks the local comparator only, not
// a software ABI for a third dual-read bank bit.
module mem_bank_claim_check (
  input wire [143:0] bundle,
  input wire issue,
  input wire [2:0] dma, kv,
  output wire [3:0] bad_history, bad_rules
);
  wire [1:0] got [0:3], old_hits [0:3], rules [0:3];
  mem_bank_claim_pair #(.BANKS(2)) b2
    (bundle, issue, dma[0], kv[0], got[0], old_hits[0], rules[0]);
  mem_bank_claim_pair #(.BANKS(4)) b4
    (bundle, issue, dma[1:0], kv[1:0], got[1], old_hits[1], rules[1]);
  mem_bank_claim_pair #(.BANKS(4), .AW(10)) b4_large
    (bundle, issue, dma[1:0], kv[1:0], got[2], old_hits[2], rules[2]);
  mem_bank_claim_pair #(.BANKS(8)) b8
    (bundle, issue, dma, kv, got[3], old_hits[3], rules[3]);
  for (genvar i = 0; i < 4; i++) begin : gen_checks
    assign bad_history[i] = got[i] != old_hits[i];
    assign bad_rules[i] = got[i] != rules[i];
  end
endmodule
`else
module mem_bank_claim_tb;
  logic [143:0] bundle;
  logic issue;
  logic [1:0] dma, kv;
  wire [1:0] got4, old4, rule4, got3, old3, rule3;
  int unsigned checks;
  mem_bank_claim_pair #(.BANKS(4)) full_fabric (bundle, issue, dma, kv, got4, old4, rule4);
  mem_bank_claim_pair #(.BANKS(3)) with_hole   (bundle, issue, dma, kv, got3, old3, rule3);

  function automatic logic value4(input int n);
    case (n[1:0])
      0: return 1'b0;
      1: return 1'b1;
      2: return 1'bx;
      default: return 1'bz;
    endcase
  endfunction

  task automatic sample(input logic en, input logic [3:0] op,
                        input logic [1:0] primary, secondary, d, k);
    bundle = '0;
    bundle[135:132] = op;
    bundle[60:59] = primary;
    bundle[49:48] = secondary;
    issue = en;
    dma = d;
    kv = k;
    #1;
    if (got4 !== old4 || got3 !== old3)
      $fatal(1,"en=%b op=%b primary/dual=%b/%b dma/kv=%b/%b expected 4/3=%b/%b got=%b/%b",
             en,op,primary,secondary,d,k,old4,old3,got4,got3);
    if (!$isunknown({en,op,primary,secondary,d,k})) begin
      if (got4 !== rule4 || ((d < 3 && k < 3) && got3 !== rule3))
        $fatal(1,"Operand rule mismatch en=%b op=%b banks=%b/%b queries=%b/%b legacy=%b actual=%b rule=%b",en,op,primary,secondary,d,k,old4,got4,rule4);
    end
    checks++;
  endtask

  initial begin
    // These expected values are independent of the historical equations.
    sample(1'bx, 4'd5, 0, 0, 0, 1);
    if (got4 !== 2'bx0) $fatal(1,"Unknown issue must merge STRIDE_CFG with zero");
    sample(1'bz, 4'd5, 0, 0, 1, 0);
    if (got4 !== 2'b0x) $fatal(1,"High impedance issue lost");
    sample(1'b1, 4'b0x11, 1, 2, 0, 3);
    if (got4 !== 2'bxx) $fatal(1,"Unknown dual flag must merge read addresses");
    sample(1'b0, 4'd7, 1, 2, 2'b0x, 2'bz1);
    if (got4 !== 2'bxx) $fatal(1,"Unknown index hidden by issue gating");
    sample(1'b0, 4'd7, 1, 2, 3, 3);
    if (got3 !== 2'bxx || got4 !== 2'b00) $fatal(1,"Idle out-of-range query");
    sample(1'b1, 4'd7, 1, 2, 1, 3);
    if (got3 !== 2'b1x || got4 !== 2'b10) $fatal(1,"Active out-of-range query");

    // All 4^9 tuples of issue, opcode and the two 2-bit operands.
    // Rotate the two query IDs over those tuples, then enumerate both
    // 4-state indices independently for each binary opcode and issue state.
    for (int i = 0; i < 262144; i++)
      sample(value4(i), {value4(i>>8),value4(i>>6),value4(i>>4),value4(i>>2)},
             {value4(i>>12),value4(i>>10)}, {value4(i>>16),value4(i>>14)},
             2'((i>>10) ^ (i>>14)), 2'(~((i>>12) ^ (i>>16))));
    for (int i = 0; i < 16384; i++)
      sample(value4(i), 4'(i>>2), 1, 2, {value4(i>>8),value4(i>>6)},
             {value4(i>>12),value4(i>>10)});
    if (checks != 278534) $fatal(1,"Incomplete four-state run");
    $display("MEM_BANK_CLAIM_VCS_PASS banks=3,4 checks=%0d", checks);
    $finish;
  end
endmodule
`endif
