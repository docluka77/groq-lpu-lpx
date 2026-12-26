// Apply the row invariant to an already mapped, otherwise unmodified IMEM.
// The shift covers the entire 16-bit PC domain, including out-of-range PCs.
module groq_imem_row_equiv (
    input wire clk, rst_n, wr_en_i,
    input wire [2:0] wr_slice_i, wr_addr_i,
    input wire [143:0] wr_data_i,
    input wire [127:0] pc_slice_i,
    output wire [1151:0] bundle_o,
    output wire [7:0] pc_oob_o
);
  wire [63:0] row;
  genvar s;
  generate
    for (s = 0; s < 8; s = s + 1) begin : select_row
      assign row[8*s+:8] = 8'd1 << pc_slice_i[16*s+:16];
    end
  endgenerate
  groq_lpu_imem dut (
    .clk(clk), .rst_n(rst_n), .wr_en_i(wr_en_i),
    .wr_slice_i(wr_slice_i), .wr_addr_i(wr_addr_i), .wr_data_i(wr_data_i),
    .pc_slice_i(pc_slice_i), .pc_row_i(row), .bundle_o(bundle_o), .pc_oob_o(pc_oob_o)
  );
endmodule
