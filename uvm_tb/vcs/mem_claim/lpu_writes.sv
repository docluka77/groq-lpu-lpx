// End-to-end 144-bit MEM tests. One actual fabric hop supplies the operand,
// then a synchronous SRAM read and the return hop expose the stored word.
`timescale 1ns/1ps
module mem_host_writes_tb;
  import groq_pkg::*;
  bit clk, rst_n;
  bit [7:0][143:0] program_bus;
  bit [7:0][15:0] inject;
  bit [7:0][15:0][127:0] payload;
  bit [1:0] host_en, host_bank;
  bit [2:0] host_addr;
  bit [127:0] host_data;
  wire [7:0][15:0] east_v, west_v;
  wire [7:0][15:0][127:0] east_d, west_d;
  wire [1:0] conflicts, sec, ded;
  wire collision;
  int side, hop, channel, errors, checked, clash_checks;

  groq_lpu_top #(.P_MEM_BANKS(4), .P_MEM_BANK_ID_W(2), .P_MEM_ADDR_W(3),
                 .P_MXM_ENABLE_FP8(0), .P_MXM_ENABLE_FP16(0)) dut (
    .clk(clk), .rst_n(rst_n), .icu_enable_i(rst_n),
    .imem_vliw_bundle_i(program_bus),
    .ext_east_inject_en_i(inject), .ext_east_inject_data_i(payload),
    .ext_west_inject_en_i('0), .ext_west_inject_data_i('0),
    .ext_overwrite_allow_i(1'b0), .collision_fault_o(collision),
    .stream_valid_east_o(east_v), .stream_valid_west_o(west_v),
    .stream_data_east_o(east_d), .stream_data_west_o(west_d),
    .host_mem_w_wr_en_i(host_en[0]), .host_mem_w_bank_i(host_bank),
    .host_mem_w_addr_i(host_addr), .host_mem_w_data_i(host_data),
    .host_mem_e_wr_en_i(host_en[1]), .host_mem_e_bank_i(host_bank),
    .host_mem_e_addr_i(host_addr), .host_mem_e_data_i(host_data),
    .mem_err_inject_en_i(1'b0), .mem_err_inject_mask_i('0),
    .mem_mbist_en_i(1'b0), .mem_sleep_n_i('1),
    .bank_repair_en_w_i('0), .bank_repair_addr_w_i('0),
    .bank_repair_en_e_i('0), .bank_repair_addr_e_i('0),
    .local_chip_id_i('0), .expected_flight_cycles_i('0),
    .realsync_ext_adj_en_i(1'b0), .realsync_ext_adj_val_i('0),
    .c2c_rx_valid_i(1'b0), .c2c_rx_data_i('0), .c2c_rx_tx_timestamp_i('0),
    .c2c_rx_dst_chip_i('0), .c2c_rx_crc8_i('0),
    .ecc_single_err_o(sec), .ecc_double_err_o(ded), .bank_conflict_err_o(conflicts)
  );

  function automatic bit [127:0] pattern(input int tag);
    return {32'h5aab_0000 | side, ~tag, tag, 32'hcc33_f00d ^ tag};
  endfunction

  task automatic tick(input bit clash = 0);
    bit [1:0] expected;
    expected = clash ? (2'b01 << side) : '0;
    #3;
    if (rst_n && conflicts !== expected) begin
      $display("conflict side=%0d command=%h got=%b expected=%b",side,program_bus[hop],conflicts,expected);
      errors++;
    end
    if (clash) clash_checks++;
    if (rst_n && collision !== 1'b0) $fatal(1,"unexpected stream collision");
    clk = 1;
    #1;
    if (rst_n && {sec,ded} !== '0) $fatal(1,"ECC error side=%0d sec=%b ded=%b",side,sec,ded);
    #1 clk = 0;
    program_bus = '0;
    host_en = '0;
    inject = '0;
    #1;
  endtask

  task automatic host(input bit [1:0] bank, input bit [2:0] row, input int tag);
    host_en[side] = 1;
    host_bank = bank;
    host_addr = row;
    host_data = pattern(tag);
  endtask

  task automatic issue_mem(input bit [3:0] opcode, input bit [1:0] bank, input bit [2:0] row);
    program_bus[hop][143:140] = hop[3:0];
    program_bus[hop][135:132] = opcode;
    program_bus[hop][111:107] = channel[4:0];
    program_bus[hop][100:97] = 4'd11;
    program_bus[hop][96] = side[0];
    program_bus[hop][60:56] = {bank,row};
  endtask

  task automatic operand(input int tag);
    inject[hop-1][channel] = 1;
    payload[hop-1][channel] = pattern(tag);
    tick();
    if (east_v[hop][channel] !== 1'b1 || east_d[hop][channel] !== pattern(tag))
      $fatal(1,"missing incoming operand side=%0d tag=%0d",side,tag);
  endtask

  task automatic returned(input int tag);
    logic valid;
    logic [127:0] data;
    tick();
    valid = side[0] ? west_v[hop-1][11] : east_v[hop+1][11];
    data  = side[0] ? west_d[hop-1][11] : east_d[hop+1][11];
    if (valid !== 1'b1 || data !== pattern(tag)) begin
      $display("read side=%0d tag=%0d valid=%b got=%h expected=%h",side,tag,valid,data,pattern(tag));
      errors++;
    end
    checked++;
  endtask

  task automatic readback(input bit [1:0] bank, input bit [2:0] row, input int tag);
    issue_mem(side[0] ? MEM_READ_WEST : MEM_READ_EAST,bank,row);
    tick();
    returned(tag);
  endtask

  initial begin
    repeat (2) tick();
    rst_n = 1;
    tick();
    for (side = 0; side < 2; side++) begin
      hop = side[0] ? SLICE_MEM_E : SLICE_MEM_W;
      channel = 3 + side;
      // A missed write must return a known sentinel, never uninitialized X.
      for (int b = 0; b < 4; b++)
        for (int a = 0; a < 8; a++) begin
          host(b[1:0],a[2:0],8*b+a);
          tick();
        end

      operand(100);
      issue_mem(MEM_WRITE_EAST,0,2);
      host(1,6,101);
      tick();
      readback(0,2,100);
      readback(1,6,101);

      // Three independent banks in one cycle, including the dual read.
      operand(110);
      issue_mem(MEM_RW_DUAL_BANK,1,4);
      program_bus[hop][49:48] = 3;
      program_bus[hop][47:40] = 5;
      host(2,0,111);
      tick();
      returned(29);
      readback(1,4,110);
      readback(2,0,111);

      // The host must not become the base address of the VLIW write AGU.
      issue_mem(MEM_STRIDE_CFG,0,1);
      program_bus[hop][55:48] = 2;
      program_bus[hop][47:40] = 4;
      host(3,7,120);
      tick();
      operand(121);
      issue_mem(MEM_WRITE_WEST,0,0);
      program_bus[hop][19] = 1;
      host(2,6,122);
      tick();
      // No valid stream this time. Only the host writes, without an AGU step.
      issue_mem(MEM_WRITE_EAST,0,0);
      program_bus[hop][19] = 1;
      host(2,7,123);
      tick();
      operand(124);
      issue_mem(MEM_WRITE_EAST,0,0);
      program_bus[hop][19] = 1;
      tick();
      readback(3,7,120);
      readback(0,1,121);
      readback(2,6,122);
      readback(2,7,123);
      readback(0,3,124);
      readback(0,5,5);

      // One physical write port per bank. Host wins, conflict is visible.
      operand(130);
      issue_mem(MEM_WRITE_EAST,1,0);
      host(1,3,131);
      tick(1);
      readback(1,0,8);
      readback(1,3,131);
    end
    if (errors || checked != 26 || clash_checks != 2)
      $fatal(1,"MEM host merge errors=%0d checks=%0d clashes=%0d",errors,checked,clash_checks);
    $display("MEM_HOST_WRITES_PASS sides=2 readbacks=%0d conflicts=%0d",checked,clash_checks);
    $finish;
  end
endmodule
