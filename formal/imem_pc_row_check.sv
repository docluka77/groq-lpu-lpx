// Any current store contents and full PC. The shift is an independent
// specification of the ICU sideband proven in icu_pc_row_check.sv.
module imem_pc_row_check (
  input logic clk, rst_n, wr_en,
  input logic [2:0] wr_slice, wr_addr,
  input logic [143:0] wr_data,
  input logic [7:0][15:0] pc,
  output logic [7:0] bad_read,
  output logic [7:0][7:0] bad_write, bad_reset
);
  wire [7:0][7:0] row;
  wire [7:0][143:0] fetched;
  wire [7:0] oob;
  groq_lpu_imem #(.P_DEPTH(8), .P_PC_ROW(1'b1)) dut (
    .clk(clk), .rst_n(rst_n), .wr_en_i(wr_en), .wr_slice_i(wr_slice),
    .wr_addr_i(wr_addr), .wr_data_i(wr_data), .pc_slice_i(pc), .pc_row_i(row),
    .bundle_o(fetched), .pc_oob_o(oob)
  );

  for (genvar s = 0; s < 8; s++) begin : gen_slice
    assign row[s] = (8'b1 << pc[s]);
    wire outside_store = pc[s] >= 16'd8;
    // Explicit 144-bit HALT encoding, including the slice number.
    localparam logic [143:0] HALT = {4'(s), 4'd6, 136'd0};
    wire [143:0] reference = outside_store ? HALT : dut.mem[s][pc[s][2:0]];
    assign bad_read[s] = (oob[s] != outside_store) || (fetched[s] != reference);
    for (genvar a = 0; a < 8; a++) begin : gen_word
      logic [143:0] saved;
      wire selected = wr_en && (wr_slice == 3'(s)) && (wr_addr == 3'(a));
      always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) saved <= '0;
        else saved <= selected ? wr_data : dut.mem[s][a];
      end
      assign bad_write[s][a] = (dut.mem[s][a] != saved);
      assign bad_reset[s][a] = (dut.mem[s][a] != 144'd0);
    end
  end
endmodule
