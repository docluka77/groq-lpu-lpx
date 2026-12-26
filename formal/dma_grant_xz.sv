// Four-state cross product over nine control bits in the extracted same-state cones.
// Use a zero payload and drive one parity bit through all four states.
module tb_dma_grant_xz;
  logic clk=0, rst_n=1, active_i;
  logic [1:0] target_i;
  logic [594:0] other_i='0;
  logic [15:0] global_cycle_i='0;
  logic vliw_active_window_i, vliw_sram_busy_i, vliw_sram_w_busy_i, vliw_sram_e_busy_i;
  logic desc_push_valid_i=0, dma_payload_valid_i;
  logic [127:0] desc_push_data_i='0, dma_payload_data_i='0;
  logic [15:0] dma_payload_parity_i;
  logic [7:0] gold_ctrl, dut_ctrl;
  logic bad_match, bad_contract;
  logic [8:0] v;
  int binary, uncertain, writes, stalled;

  dma_grant_miter dut (.*);
  initial begin
    for(int n=0; n<262144; n++) begin
      for (int j=0; j<9; j++) begin
        case ((n >> (2*j)) & 3)
          0:v[j]=1'b0;
          1:v[j]=1'b1;
          2:v[j]=1'bx;
          default:v[j]=1'bz;
        endcase
      end
      dma_payload_parity_i='0;
      {active_i,target_i,dma_payload_valid_i,vliw_active_window_i,vliw_sram_busy_i,
       vliw_sram_w_busy_i,vliw_sram_e_busy_i,dma_payload_parity_i[0]}=v;
      #1;
      if (gold_ctrl !== dut_ctrl || dut.rest[0] !== dut.rest[1])
        $fatal(1,"grant divergence v=%b old=%b new=%b",v,gold_ctrl,dut_ctrl);
      if ($isunknown(v)) begin
        uncertain++;
      end else begin
        binary++;
        if ({bad_match,bad_contract} !== 2'b00)
          $fatal(1,"binary contract v=%b old=%b new=%b",v,gold_ctrl,dut_ctrl);
        if (dut_ctrl[1:0] == 2'b11) writes++;
        if (target_i == 3 && dut_ctrl[6]) stalled++;
      end
    end
    if (binary!=512 || uncertain!=261632 || writes!=1 || stalled!=30)
      $fatal(1,"coverage incomplete binary=%d xz=%d writes=%d stalled=%d",
             binary,uncertain,writes,stalled);
    $display("DMA_GRANT_XZ_PASS binary=%0d xz=%0d broadcast_writes=%0d broadcast_stalls=%0d",
             binary,uncertain,writes,stalled);
    $finish;
  end
endmodule
