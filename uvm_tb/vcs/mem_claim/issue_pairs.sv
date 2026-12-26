// Archive groq_lpu_top as groq_lpu_top_ref with a distinct include guard.
// Check physical macro pins before the active edge, then the MEM response
// and its next registered fabric hop against independently scheduled tags.
`timescale 1ns/1ps
module tb_mem_issue_pairs;
  import groq_pkg::*;
  bit clk, rst_n;
  logic run_icu;
  logic [7:0][143:0] insn;
  bit [7:0][15:0] inject;
  bit [7:0][15:0][127:0] payload;
  logic [1:0] host_en;
  bit [1:0] host_bank;
  bit [2:0] host_addr;
  bit [127:0] host_data;
  logic [1:0][3:0] repair;
  int side, hop, sid, cycles, checked, pending, pin_checks;
  int same_read, same_write, blocked, cross_bank, conflicts, xcases, agu, spare;

`define ISSUE_PORTS \
    .clk(clk), .rst_n(rst_n), .icu_enable_i(run_icu), .imem_vliw_bundle_i(insn), \
    .ext_east_inject_en_i(inject), .ext_east_inject_data_i(payload), \
    .ext_west_inject_en_i('0), .ext_west_inject_data_i('0), .ext_overwrite_allow_i(1'b0), \
    .host_mem_w_wr_en_i(host_en[0]), .host_mem_w_bank_i(host_bank), \
    .host_mem_w_addr_i(host_addr), .host_mem_w_data_i(host_data), \
    .host_mem_e_wr_en_i(host_en[1]), .host_mem_e_bank_i(host_bank), \
    .host_mem_e_addr_i(host_addr), .host_mem_e_data_i(host_data), \
    .mem_err_inject_en_i(1'b0), .mem_err_inject_mask_i('0), \
    .mem_mbist_en_i(1'b0), .mem_sleep_n_i('1), \
    .bank_repair_en_w_i(repair[0]), .bank_repair_addr_w_i(3'd5), \
    .bank_repair_en_e_i(repair[1]), .bank_repair_addr_e_i(3'd5), \
    .local_chip_id_i('0), .expected_flight_cycles_i('0), \
    .realsync_ext_adj_en_i(1'b0), .realsync_ext_adj_val_i('0), \
    .c2c_rx_valid_i(1'b0), .c2c_rx_data_i('0), .c2c_rx_tx_timestamp_i('0), \
    .c2c_rx_dst_chip_i('0), .c2c_rx_crc8_i('0)
`define ISSUE_PARAMS .P_MEM_BANKS(4), .P_MEM_BANK_ID_W(2), .P_MEM_ADDR_W(3), \
                      .P_MXM_ENABLE_FP8(0), .P_MXM_ENABLE_FP16(0), .P_PC_ROW(1)
  groq_lpu_top     #(`ISSUE_PARAMS) dut  (`ISSUE_PORTS);
  groq_lpu_top_ref #(`ISSUE_PARAMS) gold (`ISSUE_PORTS);
`undef ISSUE_PARAMS
`undef ISSUE_PORTS

  // [implementation][side][bank][subword] = {CE_n, WE_n, row}.
  wire [1:0][1:0][3:0][1:0][4:0] pins;
`define TAP_MEM(I,S,M) \
    assign pins[I][S][b][w] = {M.gen_banks[b].gen_sub_macro[w].u_sram_macro.ce_n, \
                               M.gen_banks[b].gen_sub_macro[w].u_sram_macro.we_n, \
                               M.gen_banks[b].gen_sub_macro[w].u_sram_macro.addr};
  for (genvar b = 0; b < 4; b++) begin : banks
    for (genvar w = 0; w < 2; w++) begin : words
      `TAP_MEM(0,0,gold.u_mem_w)
      `TAP_MEM(0,1,gold.u_mem_e)
      `TAP_MEM(1,0,dut.u_mem_w)
      `TAP_MEM(1,1,dut.u_mem_e)
    end
  end
`undef TAP_MEM

  function automatic bit [127:0] data(input int t);
    return {32'h5300_0080 ^ side, ~t, t, 32'h98ba_dcfe ^ t};
  endfunction

  task automatic command(input logic [3:0] op, input int primary, input int secondary = 0);
    insn[hop][143:140] = hop[3:0];
    insn[hop][135:132] = op;
    insn[hop][111:107] = sid[4:0];
    insn[hop][100:97] = 11;
    insn[hop][96] = side[0];
    insn[hop][60:56] = primary[4:0];
    insn[hop][49:48] = secondary[4:3];
    insn[hop][42:40] = secondary[2:0];
  endtask

  task automatic host(input int loc, input int tag);
    host_en[side] = 1;
    host_bank = loc[4:3];
    host_addr = loc[2:0];
    host_data = data(tag);
  endtask

`define MEM_MATCH(S) \
    if (dut.S !== gold.S) $fatal(1,"cycle=%0d side=%0d signal=%s differs",cycles,side,`"S`");
  task automatic compare_pair;
    `MEM_MATCH(slice_vliw_valid_o)
    `MEM_MATCH(slice_vliw_bundle_o)
    `MEM_MATCH(pc_slice_o)
    `MEM_MATCH(bank_conflict_err_o)
    `MEM_MATCH(ecc_single_err_o)
    `MEM_MATCH(ecc_double_err_o)
    `MEM_MATCH(stream_valid_east_o)
    `MEM_MATCH(stream_valid_west_o)
    `MEM_MATCH(stream_data_east_o)
    `MEM_MATCH(stream_data_west_o)
    `MEM_MATCH(mem_w_wr_valid)
    `MEM_MATCH(mem_e_wr_valid)
    `MEM_MATCH(mem_w_wr_data)
    `MEM_MATCH(mem_e_wr_data)
    `MEM_MATCH(mem_w_out_valid)
    `MEM_MATCH(mem_e_out_valid)
    `MEM_MATCH(mem_w_rd_done)
    `MEM_MATCH(mem_e_rd_done)
    `MEM_MATCH(mem_w_wr_done)
    `MEM_MATCH(mem_e_wr_done)
    if (dut.mem_w_out_valid === 1'b1) begin
      `MEM_MATCH(mem_w_out_data)
    end
    if (dut.mem_e_out_valid === 1'b1) begin
      `MEM_MATCH(mem_e_out_data)
    end
  endtask
`undef MEM_MATCH

  // rd and wr are expected physical transfers (8*bank + row), after
  // arbitration and AGU. A suppressed read must not produce any response.
  task automatic tick(input int rd = -1, wr = -1, tag = -1,
                      input logic clash = 0, input bit issued = 1);
    logic [1:0] errors;
    int loc;
    bit write_hit;
    cycles++;
    #3;
    if (rst_n) begin
      compare_pair();
      errors = '0;
      errors[side] = clash;
      if (dut.slice_vliw_valid_o[hop] !== issued || dut.bank_conflict_err_o !== errors ||
          dut.collision_fault_o !== 0 || gold.collision_fault_o !== 0)
        $fatal(1,"cycle=%0d side=%0d issue=%b clash=%b cmd=%h",
               cycles,side,dut.slice_vliw_valid_o[hop],dut.bank_conflict_err_o,insn[hop]);
      if (!issued) blocked++;
      if (clash === 1'b1) conflicts++;
      for (int s = 0; s < 2; s++) for (int b = 0; b < 4; b++) begin
        loc = -1;
        write_hit = 0;
        if (s == side && rd >= 0 && rd/8 == b) loc = rd;
        if (s == side && wr >= 0 && wr/8 == b) begin loc = wr; write_hit = 1; end
        if (host_en[s] === 1'b1 && host_bank == b) begin
          loc = {host_bank,host_addr};
          write_hit = 1;
        end
        for (int i = 0; i < 2; i++) for (int w = 0; w < 2; w++) begin
          if (pins[i][s][b][w][4:3] !== {(loc < 0),!write_hit} ||
              (loc >= 0 && pins[i][s][b][w][2:0] !== loc[2:0]))
            $fatal(1,"cycle=%0d impl=%0d side=%0d bank=%0d sub=%0d pins=%b loc=%0d write=%b cmd=%h",
                   cycles,i,s,b,w,pins[i][s][b][w],loc,write_hit,insn[hop]);
          pin_checks++;
        end
      end
    end
    clk = 1;
    #1;
    compare_pair();
    if ({dut.mem_e_out_valid,dut.mem_w_out_valid} !== (rd < 0 ? 2'b00 : (2'b01 << side)) ||
        {dut.ecc_single_err_o,dut.ecc_double_err_o} !== '0 ||
        ((rd >= 0) != (tag >= 0)))
      $fatal(1,"cycle=%0d read-valid/ECC rd=%0d tag=%0d",cycles,rd,tag);
    if (rd >= 0 && (side ? dut.mem_e_out_data : dut.mem_w_out_data) !== data(tag))
      $fatal(1,"cycle=%0d wrong MEM data side=%0d location=%0d tag=%0d",cycles,side,rd,tag);
    if (pending >= 0) begin
      if ((side ? dut.stream_valid_west_o[6][11] : dut.stream_valid_east_o[2][11]) !== 1'b1 ||
          (side ? dut.stream_data_west_o[6][11] : dut.stream_data_east_o[2][11]) !== data(pending))
        $fatal(1,"cycle=%0d missing fabric return side=%0d tag=%0d",cycles,side,pending);
      checked++;
    end
    pending = tag;
    #1 clk = 0;
    insn = '0;
    inject = '0;
    host_en = '0;
    run_icu = 1;
    #1;
  endtask

  task automatic operand(input int t);
    inject[hop-1][sid] = 1;
    payload[hop-1][sid] = data(t);
    tick();
    if (dut.stream_valid_east_o[hop][sid] !== 1'b1 ||
        dut.stream_data_east_o[hop][sid] !== data(t))
      $fatal(1,"cycle=%0d missing source operand tag=%0d",cycles,t);
  endtask

  task automatic readback(input int loc, t);
    command(side ? MEM_READ_WEST : MEM_READ_EAST,loc);
    tick(loc,-1,t);
  endtask

  initial begin
    logic u;
    rst_n = 0; run_icu = 0; insn = '0; repair = '0; host_en = '0;
    hop = SLICE_MEM_W; pending = -1;
    repeat (2) tick();
    rst_n = 1;
    tick();
    for (side = 0; side < 2; side++) begin
      hop = side ? SLICE_MEM_E : SLICE_MEM_W;
      sid = 3 + side;
      for (int a = 0; a < 32; a++) begin host(a,a); tick(); end
      // Same-bank dual with no input must read the secondary row.
      for (int a = 0; a < 32; a++) begin
        command(MEM_RW_DUAL_BANK,a^7,a);
        tick(a,-1,a);
        same_read++;
      end
      for (int b = 0; b < 4; b++) begin
        operand(100+b);
        command(MEM_RW_DUAL_BANK,8*b+1,8*b+6);
        tick(-1,8*b+1,-1,1);
        readback(8*b+1,100+b);
        readback(8*b+6,8*b+6);
        same_write++;
      end

      operand(140);
      command(MEM_RW_DUAL_BANK,2,14);
      host(20,141);
      tick(14,2,14);
      readback(2,140);
      readback(20,141);
      cross_bank++;
      operand(150);
      command(MEM_RW_DUAL_BANK,3,12);
      host(13,151);
      tick(-1,3,-1,1);
      readback(3,150);
      readback(13,151);
      cross_bank++;

      // The inactive instruction must not mask the host or overwrite a row.
      operand(160);
      command(MEM_RW_DUAL_BANK,4,21);
      host(23,161);
      run_icu = 0;
      tick(-1,-1,-1,0,0);
      insn[hop][139:136] = ICU_NOP_DELAY;
      insn[hop][87:72] = 1;
      operand(162);
      command(MEM_RW_DUAL_BANK,4,21);
      tick(-1,-1,-1,0,0);
      readback(4,4);
      readback(23,161);

      // Linear read and write AGUs step independently. A missing operand
      // and a same-bank host collision must both leave the write AGU still.
      command(MEM_STRIDE_CFG,1);
      insn[hop][55:48] = 2;
      insn[hop][47:40] = 4;
      tick();
      command(MEM_RW_DUAL_BANK,7,2);
      insn[hop][19:18] = 3;
      tick(1,-1,100);
      operand(200);
      command(MEM_RW_DUAL_BANK,7,30);
      insn[hop][19:18] = 3;
      host(23,201);
      tick(27,1,27);
      operand(202);
      command(MEM_WRITE_WEST,7);
      insn[hop][19] = 1;
      host(4,203);
      tick(-1,-1,-1,1);
      operand(204);
      command(MEM_WRITE_EAST,7);
      insn[hop][19] = 1;
      tick(-1,3);
      readback(1,200);
      readback(3,204);
      readback(4,203);
      readback(23,201);
      agu += 4;

      repair[side][2] = 1;
      operand(210);
      command(MEM_RW_DUAL_BANK,21,31);
      tick(31,21,31);
      readback(21,210);
      repair[side][2] = 0;
      readback(21,21);
      spare++;

      for (int z = 0; z < 2; z++) begin
        u = z ? 1'bz : 1'bx;
        if (!$isunknown(u)) $fatal(1,"requires four-state simulation");
        command(MEM_RW_DUAL_BANK,16,22);
        insn[hop][58:56] = {3{u}};
        tick(22,-1,22);
        operand(220+z);
        command(MEM_RW_DUAL_BANK,16,22);
        insn[hop][42:40] = {3{u}};
        tick(-1,16,-1,1);
        readback(16,220+z);
        operand(230+z);
        command(MEM_WRITE_EAST,21);
        repair[side][2] = u;
        host(21,230+z);
        host_en[side] = u;
        tick(-1,21,-1,1'bx);
        repair[side][2] = 0;
        readback(21,230+z);
        repair[side][2] = 1;
        readback(21,210);
        repair[side][2] = 0;
        command(MEM_RW_DUAL_BANK,18,22);
        insn[hop][60:40] = {21{u}};
        insn[hop][111:107] = {5{u}};
        run_icu = 0;
        host(19,240+z);
        tick(-1,-1,-1,0,0);
        readback(19,240+z);

        // An unknown issue masks this nonzero SID to a partially
        // unknown value. It cannot match an input stream. A raw SID
        // leaking to authorization would turn the host collision into X.
        operand(250+z);
        command(MEM_WRITE_WEST,0);
        host(0,260+z);
        run_icu = u;
        #3;
        compare_pair();
        if (dut.slice_vliw_valid_o[hop] !== 1'bx ||
            (side ? dut.mem_e_wr_valid : dut.mem_w_wr_valid) !== 1'b0 ||
            dut.bank_conflict_err_o !== '0)
          $fatal(1,"unknown issue authorized a stream write");
        host_en = '0;
        insn = '0;
        // Probe uncertain issue combinationally only. Masking bank 2 by
        // valid=X leaves bank bit 0 known, so CE is X on banks 0 and 2.
        command(MEM_READ_EAST,16);
        run_icu = u;
        #3;
        compare_pair();
        if (dut.slice_vliw_valid_o[hop] !== 1'bx) $fatal(1,"expected X issue");
        for (int i = 0; i < 2; i++) for (int b = 0; b < 4; b++)
          for (int w = 0; w < 2; w++)
            if (pins[i][side][b][w][4:3] !== {b[0] ? 1'b1 : 1'bx,1'b1})
              $fatal(1,"unexpected uncertain controls impl=%0d bank=%0d pins=%b",
                     i,b,pins[i][side][b][w]);
        insn = '0;
        run_icu = 1;
        tick();
        xcases++;
      end
      tick();
    end
    if (same_read != 64 || same_write != 8 || cross_bank != 4 || blocked != 8 ||
        conflicts != 16 || agu != 8 || spare != 2 || xcases != 4 || pending >= 0 ||
        checked != 132 || pin_checks != (cycles-2)*32)
      $fatal(1,"coverage reads=%0d hits=%0d blocked=%0d conflicts=%0d",checked,pin_checks,blocked,conflicts);
    $display("MEM_ISSUE_PAIRS_PASS cycles=%0d pins=%0d reads=%0d same_read=%0d same_write=%0d cross=%0d blocked=%0d conflicts=%0d agu=%0d spare=%0d xz=%0d",
             cycles,pin_checks,checked,same_read,same_write,cross_bank,blocked,conflicts,agu,spare,xcases);
    $finish;
  end
endmodule
