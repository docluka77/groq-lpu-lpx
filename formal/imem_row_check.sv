// Prove the actual internal row enables before allowing the Formality
// front end to continue past its potential overlap diagnostic.
module imem_row_check (
  input logic clk, rst_n,
  input logic wr_en,
  input logic [2:0] wr_slice, wr_addr,
  input logic [143:0] wr_data,
  input logic [7:0][15:0] pc,
  output logic [7:0] bad
);
  wire [7:0][143:0] bundle;
  wire [7:0] oob;
  groq_lpu_imem #(.P_NUM_SLICES(8), .P_DEPTH(8)) dut (
    .clk(clk), .rst_n(rst_n), .wr_en_i(wr_en), .wr_slice_i(wr_slice),
    .wr_addr_i(wr_addr), .wr_data_i(wr_data), .pc_slice_i(pc),
    .pc_row_i   ('0),
    .bundle_o(bundle), .pc_oob_o(oob)
  );
  for (genvar s = 0; s < 8; s++) begin : gen_check
    wire [7:0] hit = dut.gen_predecode.gen_fetch[s].row_hit;
    // At most one bit, and exactly the requested row for any in-range PC.
    assign bad[s] = ((hit & (hit - 8'd1)) != 0) ||
                    (hit != (8'd1 << pc[s])) || (oob[s] != (pc[s] >= 16'd8));
  end
endmodule
