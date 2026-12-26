// Behavioral binary-address reference for the physical IMEM row interface.
// All 128 PC bits and all host writes remain independent inputs.
module groq_imem_row_equiv (
    input wire clk, rst_n, wr_en_i,
    input wire [2:0] wr_slice_i, wr_addr_i,
    input wire [143:0] wr_data_i,
    input wire [127:0] pc_slice_i,
    output wire [1151:0] bundle_o,
    output wire [7:0] pc_oob_o
);
  logic [143:0] mem [0:7][0:7];
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int s = 0; s < 8; s++)
        for (int a = 0; a < 8; a++)
          mem[s][a] <= '0;
    end else if (wr_en_i) begin
      mem[wr_slice_i][wr_addr_i] <= wr_data_i;
    end
  end
  for (genvar s = 0; s < 8; s++) begin : slice
    wire [15:0] addr = pc_slice_i[16*s+:16];
    assign pc_oob_o[s] = addr >= 16'd8;
    assign bundle_o[144*s+:144] = pc_oob_o[s] ? {4'(s), 4'd6, 136'd0} : mem[s][addr[2:0]];
  end
endmodule
