// Compile the archived LPU as groq_lpu_top_ref with a distinct include guard.
// The reference checks every cycle, including invalid payload hold behavior.
// Separate protocol checks use the externally driven schedule and packets.
`timescale 1ns/1ps
module nim_preselect_tb;
  import groq_pkg::*;
  localparam logic [3:0] CHIP = 4'h6;
`ifdef NIM_PIPELINE
  localparam bit PIPELINE = 1'b1;
`else
  localparam bit PIPELINE = 1'b0;
`endif
  bit clk, rst_n;
  logic enable_icu;
  logic [7:0][143:0] bundle;
  bit [7:0][15:0] east_en, west_en;
  logic [7:0][15:0][127:0] east_in, west_in;
  bit rx_valid;
  logic [127:0] rx_data;
  logic [15:0] rx_ts;
  logic [3:0] rx_dst;
  logic [7:0] rx_crc;

`define NIM_LPU_INPUTS \
    .clk(clk), .rst_n(rst_n), .icu_enable_i(enable_icu), \
    .imem_vliw_bundle_i(bundle), .ext_overwrite_allow_i(1'b0), \
    .ext_east_inject_en_i(east_en), .ext_east_inject_data_i(east_in), \
    .ext_west_inject_en_i(west_en), .ext_west_inject_data_i(west_in), \
    .host_mem_w_wr_en_i(1'b0), .host_mem_w_bank_i('0), \
    .host_mem_w_addr_i('0), .host_mem_w_data_i('0), \
    .host_mem_e_wr_en_i(1'b0), .host_mem_e_bank_i('0), \
    .host_mem_e_addr_i('0), .host_mem_e_data_i('0), \
    .mem_err_inject_en_i(1'b0), .mem_err_inject_mask_i('0), \
    .mem_mbist_en_i(1'b0), .mem_sleep_n_i('1), \
    .bank_repair_en_w_i('0), .bank_repair_addr_w_i('0), \
    .bank_repair_en_e_i('0), .bank_repair_addr_e_i('0), \
    .local_chip_id_i(CHIP), .expected_flight_cycles_i(16'd0), \
    .realsync_ext_adj_en_i(1'b0), .realsync_ext_adj_val_i('0), \
    .c2c_rx_valid_i(rx_valid), .c2c_rx_data_i(rx_data), \
    .c2c_rx_tx_timestamp_i(rx_ts), .c2c_rx_dst_chip_i(rx_dst), .c2c_rx_crc8_i(rx_crc)
  groq_lpu_top #(.P_MEM_ADDR_W(3), .P_MXM_ENABLE_FP8(0), .P_MXM_ENABLE_FP16(0),
                  .P_VXM_PIPE_STAGE(PIPELINE), .P_PC_ROW(PIPELINE))
    dut (`NIM_LPU_INPUTS);
  groq_lpu_top_ref #(.P_MEM_ADDR_W(3), .P_MXM_ENABLE_FP8(0), .P_MXM_ENABLE_FP16(0),
                  .P_VXM_PIPE_STAGE(PIPELINE), .P_PC_ROW(PIPELINE))
    old_lpu (`NIM_LPU_INPUTS);
`undef NIM_LPU_INPUTS

  int ticks, sends, loops, sums, forwards, blocked;
  bit [15:0] epoch;
  bit [31:0] seen_sid;
  bit [63:0] seen_route;
  bit [3:0] last_dst, reinject_sid;
  bit reinject;
  logic [127:0] reinject_data;
  typedef struct packed {
    bit tx, eject, due, crc_error, ping, deskew_error;
    logic [127:0] data;
    logic [3:0] dst;
    logic [1:0] port_id;
  } expected_t;
  expected_t want;

  function automatic logic [127:0] pattern(input int tag, input int sid);
    // Include both signs and force both saturation limits in the reduction.
    return {32'h7a87_01ff, 32'hc503_9a17 ^ tag, 32'h8abc_4321 ^ sid, tag * 32'd37 + sid};
  endfunction

  // Serial MSB-first CRC per byte, low payload byte first, then timestamp.
  function automatic logic [7:0] crc(input logic [127:0] d, input logic [15:0] ts);
    logic [143:0] packet;
    logic [7:0] c;
    packet = {ts,d};
    c = '1;
    for (int i = 0; i < 18; i++)
      for (int b = 7; b >= 0; b--)
        c = (c << 1) ^ ((c[7] ^ packet[8*i+b]) ? 8'h07 : 8'h00);
    return c;
  endfunction

  function automatic logic [127:0] reduce8(input logic [127:0] a,b);
    int x, y, z;
    for (int i = 0; i < 16; i++) begin
      x = $signed(a[8*i+:8]);
      y = $signed(b[8*i+:8]);
      z = x + y;
      reduce8[8*i+:8] = (z > 127) ? 8'h7f : (z < -128) ? 8'h80 : z[7:0];
    end
  endfunction

  task automatic command(input logic [3:0] op, input logic [4:0] sid, input logic [5:0] path);
    bundle[0][119:116] = op;
    bundle[0][111:107] = sid;
    bundle[0][106:102] = ~sid;
    bundle[0][100:97]  = epoch[3:0] ^ 4'hb;
    bundle[0][21:16]   = path;
    bundle[0][15:0]    = ~epoch;
  endtask

  task automatic incoming(input logic [127:0] word, input logic [3:0] dst,
                          input int lead = 0, input bit bad = 0);
    rx_valid = 1;
    rx_data = word;
    rx_dst = dst;
    rx_ts = epoch + lead;
    rx_crc = crc(word,rx_ts) ^ {7'd0,bad};
    want.crc_error = bad;
  endtask

  task automatic transmit(input logic [127:0] word, input logic [5:0] path);
    want.tx = 1;
    want.data = word;
    want.dst = path[3:0];
    want.port_id = 0;
    if (path[3:2] != CHIP[3:2]) want.port_id = 1;
    if (path[5:4] === 2'b11 && path[3:0] != CHIP) want.port_id = 2;
  endtask

`define NIM_PAIR(sig) \
    if (dut.sig !== old_lpu.sig) \
      $fatal(1,"cycle=%0d %s mismatch %s instruction=%h",ticks,phase,`"sig`",bundle[0]);
  task automatic compare_pair(input string phase);
    `NIM_PAIR(imem_fetch_en_o)
    `NIM_PAIR(pc_slice_o)
    `NIM_PAIR(pc_row_o)
    for (int s = 0; s < 8; s++) begin
      logic [7:0] row;
      row = PIPELINE ? (8'h01 << dut.pc_slice_o[s]) : '0;
      if ($isunknown(dut.pc_slice_o[s]) || dut.pc_row_o[s] !== row)
        $fatal(1,"cycle=%0d %s slice=%0d PC=%h row=%h expected=%h",ticks,phase,s,
               dut.pc_slice_o[s],dut.pc_row_o[s],row);
    end
    `NIM_PAIR(slice_vliw_valid_o)
    `NIM_PAIR(slice_vliw_bundle_o)
    `NIM_PAIR(slice_halted_o)
    `NIM_PAIR(barrier_waiting_o)
    `NIM_PAIR(barrier_release_pulse_o)
    `NIM_PAIR(barrier_release_cnt_o)
    `NIM_PAIR(c2c_tx_valid_o)
    `NIM_PAIR(c2c_tx_data_o)
    `NIM_PAIR(c2c_tx_timestamp_o)
    `NIM_PAIR(c2c_tx_dst_chip_o)
    `NIM_PAIR(c2c_tx_crc8_o)
    `NIM_PAIR(c2c_tx_port_sel_o)
    `NIM_PAIR(c2c_crc_err_o)
    `NIM_PAIR(deskew_release_valid_o)
    `NIM_PAIR(realsync_drift_fault_o)
    `NIM_PAIR(realsync_aligned_time_o)
    `NIM_PAIR(measured_skew_o)
    `NIM_PAIR(nim_ping_ack)
    `NIM_PAIR(nim_stream_out_valid)
    `NIM_PAIR(nim_stream_out_data)
    `NIM_PAIR(nim_deskew_target_unused)
    `NIM_PAIR(nim_deskew_err)
    `NIM_PAIR(u_nim.nim_op_i)
    `NIM_PAIR(stream_valid_east_o)
    `NIM_PAIR(stream_valid_west_o)
    `NIM_PAIR(stream_data_east_o)
    `NIM_PAIR(stream_data_west_o)
    `NIM_PAIR(collision_fault_o)
    `NIM_PAIR(collision_sticky_o)
    // Preselected operands can change on bubbles. Compare them only on issue.
    if (dut.slice_vliw_valid_o[0] === 1'b1) begin
      `NIM_PAIR(nim_stream_in_valid)
      `NIM_PAIR(nim_stream_in_data)
      `NIM_PAIR(u_nim.tx_dst_chip_i)
      `NIM_PAIR(u_nim.ugal_nonminimal_en_i)
      `NIM_PAIR(u_nim.link_congested_i)
    end
  endtask
`undef NIM_PAIR

  task automatic tick(input logic issued = 1'b1);
    bit [15:0] next_east;
    ticks++;
    for (int j = 0; j < 16; j++) begin
      east_in[0][j] = pattern(epoch,j);
      west_in[1][j] = pattern(epoch,j+16);
    end
    #3;
    if (rst_n) begin
      compare_pair("before");
      if (dut.slice_vliw_valid_o[0] !== issued || dut.realsync_aligned_time_o[15:0] !== epoch ||
          dut.deskew_release_valid_o !== want.due || dut.c2c_crc_err_o !== want.crc_error ||
          dut.nim_deskew_err !== want.deskew_error || dut.icu_drift_fault !== 1'b0 ||
          dut.realsync_drift_fault_o !== want.deskew_error || dut.collision_fault_o !== 1'b0)
        $fatal(1,"cycle=%0d schedule issue=%b due=%b crc_err=%b instruction=%h",
               ticks,dut.slice_vliw_valid_o[0],dut.deskew_release_valid_o,dut.c2c_crc_err_o,bundle[0]);
      if (issued === 1'b0) blocked++;
    end
    clk = 1;
    #1;
    compare_pair("after");
    if ({dut.c2c_tx_valid_o,dut.nim_stream_out_valid,dut.nim_ping_ack} !==
        {want.tx,want.eject,want.ping})
      $fatal(1,"cycle=%0d unexpected TX/eject/ping instruction=%h",ticks,bundle[0]);
    if (want.tx) begin
      if ({dut.c2c_tx_data_o,dut.c2c_tx_timestamp_o,dut.c2c_tx_dst_chip_o,
           dut.c2c_tx_crc8_o,dut.c2c_tx_port_sel_o} !==
          {want.data,epoch,want.dst,crc(want.data,epoch),want.port_id})
        $fatal(1,"cycle=%0d TX=%h dst=%b port=%b crc=%h expected=%h dst=%b port=%b crc=%h",
               ticks,dut.c2c_tx_data_o,dut.c2c_tx_dst_chip_o,dut.c2c_tx_port_sel_o,dut.c2c_tx_crc8_o,
               want.data,want.dst,want.port_id,crc(want.data,epoch));
      case (bundle[0][119:116])
        NIM_SEND: sends++;
        NIM_LOOPBACK: loops++;
        NIM_ALLREDUCE_ADD: sums++;
        NIM_FORWARD: forwards++;
        default: $fatal(1,"cycle=%0d unexpected transmitting operation",ticks);
      endcase
    end
    if (want.eject && dut.nim_stream_out_data !== want.data)
      $fatal(1,"cycle=%0d ejection payload mismatch",ticks);
    if (rst_n) begin
      next_east = east_en[0] | (reinject ? (16'b1 << reinject_sid) : 16'd0);
      if (dut.stream_valid_east_o[0] !== '0 || dut.stream_valid_east_o[1] !== next_east ||
          dut.stream_valid_west_o[0] !== west_en[1])
        $fatal(1,"cycle=%0d boundary validity mismatch",ticks);
      for (int j = 0; j < 16; j++) begin
        if (west_en[1][j] && dut.stream_data_west_o[0][j] !== west_in[1][j])
          $fatal(1,"cycle=%0d west injection channel=%0d",ticks,j);
        if (next_east[j] && dut.stream_data_east_o[1][j] !==
            ((reinject && j == reinject_sid) ? reinject_data : east_in[0][j]))
          $fatal(1,"cycle=%0d east injection channel=%0d",ticks,j);
      end
      if (issued === 1'b1) last_dst = bundle[0][100:97];
    end else last_dst = 0;
    reinject = want.eject;
    reinject_sid = last_dst;
    reinject_data = want.data;
    epoch = rst_n ? epoch + 16'd1 : 0;
    #2 clk = 0;
    bundle = '0;
    want = '0;
    rx_valid = 0;
    rx_data = '0;
    rx_ts = '0;
    rx_crc = '0;
    rx_dst = '0;
    enable_icu = 1;
    #1;
  endtask

  initial begin
    #10000 $fatal(1,"NIM preselection timeout");
  end

  initial begin
    enable_icu = 0;
    bundle = '0;
    want = '0;
    tick(0);
    rst_n = 1;
    // East injection at 0 goes to 1. There is no inbound east token at 0.
    // West injection at 1 reaches the NIM at 0 one clock later.
    east_en[0] = '1;
    west_en[1] = '1;
    tick();
    for (int sid = 0; sid < 32; sid++) begin
      command(NIM_SEND,sid,6'h3d);
      if (sid >= 16) transmit(pattern(epoch-1,sid),6'h3d);
      tick();
      seen_sid[sid] = 1;
    end
    east_en = '0;
    for (int route = 0; route < 64; route++) begin
      int sid;
      sid = 16 + ((route*7) % 16);
      command(NIM_SEND,sid,route);
      transmit(pattern(epoch-1,sid),route);
      tick();
      seen_route[route] = 1;
    end

    // One valid lane, then one missing lane among live neighbors.
    for (int j = 0; j < 16; j++) begin
      west_en[1] = 16'b1 << j;
      tick();
      west_en[1] = ~(16'b1 << j);
      command(NIM_LOOPBACK,16+j,6'h3f);
      transmit(pattern(epoch-1,16+j),{2'b00,CHIP});
      want.eject = 1;
      tick();
      command(NIM_SEND,16+j,6'h3f);
      west_en[1] = '1;
      tick();
      command(NIM_ALLREDUCE_ADD,16+j,{2'b11,j[3:0]});
      incoming(pattern(epoch+100,7),CHIP);
      transmit(reduce8(pattern(epoch-1,16+j),rx_data),{2'b11,j[3:0]});
      want.due = 1;
      want.eject = 1;
      tick();
      // Forward uses RX destination and the instruction's routing flags.
      command(NIM_FORWARD,31-j,{j[1:0],~j[3:0]});
      incoming(pattern(epoch+200,4),j[3:0]);
      transmit(rx_data,{j[1:0],j[3:0]});
      tick();
    end
    command(NIM_FORWARD,25,6'h36);
    incoming(pattern(epoch,0),4'hb,0,1);
    tick();

    // Buffered data must beat unused RX wires during a later reduction.
    incoming(pattern(123,8),CHIP,2);
    tick();
    tick();
    command(NIM_ALLREDUCE_ADD,27,6'h31);
    transmit(reduce8(pattern(epoch-1,27),pattern(123,8)),6'h31);
    want.due = 1;
    want.eject = 1;
    tick();

    // Distinct bytes keep the three candidate sums distinguishable even
    // when individual lanes saturate. Check the error on the sampling edge.
    if (sums != 17) $fatal(1,"missing baseline reductions");
    begin : overlap
      logic [127:0] first, second, immediate;
      first = {16{8'h01}};
      second = {16{8'hf9}};
      immediate = {16{8'h20}};

      // Valid RX can feed the adder before its scheduled deskew release.
      command(NIM_ALLREDUCE_ADD,18,6'h11);
      incoming(first,CHIP,2);
      transmit(reduce8(pattern(epoch-1,18),first),6'h11);
      want.eject = 1;
      tick();
      tick();

      // The buffered word takes priority while a new early RX is stored.
      command(NIM_ALLREDUCE_ADD,20,6'h22);
      incoming(second,CHIP,2);
      transmit(reduce8(pattern(epoch-1,20),first),6'h22);
      want.due = 1;
      want.eject = 1;
      tick();
      tick();

      // Both words are due now. The old word wins and the tie raises
      // deskew_error for exactly this edge, without a second ejection.
      command(NIM_ALLREDUCE_ADD,30,6'h3d);
      incoming(immediate,CHIP);
      transmit(reduce8(pattern(epoch-1,30),second),6'h3d);
      want.due = 1;
      want.eject = 1;
      want.deskew_error = 1;
      tick();
      tick();
    end

    // Background release remains active while the ICU masks a raw FORWARD.
    command(NIM_FORWARD,18,6'h3c);
    enable_icu = 0;
    incoming(pattern(epoch,8),CHIP);
    want.due = 1;
    want.eject = 1;
    want.data = rx_data;
    tick(0);

    command(NIM_SEND,29,6'h35);
    bundle[0][139:136] = ICU_NOP_DELAY;
    bundle[0][87:72] = 2;
    transmit(pattern(epoch-1,29),6'h35);
    tick();
    repeat (2) begin
      command(NIM_LOOPBACK,24,6'h31);
      tick(0);
    end
    command(NIM_SEND,23,6'h3c);
    bundle[0][139:136] = ICU_SYNC_BARRIER;
    bundle[0][95:88] = 8'h02;
    tick(0);
    if (dut.barrier_waiting_o[0] !== 1'b1) $fatal(1,"barrier never blocked");
    command(NIM_LOOPBACK,22,6'h33);
    tick(0);
    command(NIM_SEND,20,6'h3c);
    bundle[1][139:136] = ICU_NOTIFY;
    tick(0);
    if (dut.barrier_release_cnt_o !== 1) $fatal(1,"barrier never released");
    command(NIM_REALSYNC_PING,31,6'h30);
    incoming(pattern(epoch,3),CHIP);
    want.due = 1;
    want.eject = 1;
    want.ping = 1;
    want.data = rx_data;
    tick();

    // Exercise unknown SID, route, opcode, and issue qualification in VCS.
    for (int i = 0; i < 2; i++) begin
      logic u;
      u = i ? 1'bz : 1'bx;
      if (!$isunknown(u)) $fatal(1,"four-state simulation required");
      for (int k = 0; k < 5; k++) begin
        command(NIM_SEND,31,6'h3f);
        bundle[0][107+k] = u;
        tick();
      end
      for (int k = 0; k < 6; k++) begin
        command(NIM_SEND,19,6'h3f);
        bundle[0][16+k] = u;
        transmit(pattern(epoch-1,19),bundle[0][21:16]);
        tick();
      end
      command({3'b000,u},31,6'h3f);
      tick();
      command(NIM_SEND,{u,4'd5},{u,u,4'h0});
      enable_icu = 0;
      tick(0);
      command(NIM_SEND,31,6'h3f);
      enable_icu = u;
      tick(1'bx);
    end

    command(NIM_SEND,16,6'h2f);
    bundle[0][139:136] = ICU_HALT;
    transmit(pattern(epoch-1,16),6'h2f);
    tick();
    command(NIM_LOOPBACK,31,6'h3f);
    tick(0);
    if (dut.slice_halted_o[0] !== 1'b1) $fatal(1,"halt not observed");
    rst_n = 0;
    tick(0);
    rst_n = 1;
    tick();
    command(NIM_SEND,31,6'h36);
    transmit(pattern(epoch-1,31),6'h36);
    tick();
    west_en = '0;
    repeat (9) tick();
    if (seen_sid !== '1 || seen_route !== '1 || sends != 95 || loops != 16 ||
        sums != 20 || forwards != 16 || blocked != 9)
      $fatal(1,"coverage sends=%0d loops=%0d reductions=%0d forwards=%0d blocked=%0d",
             sends,loops,sums,forwards,blocked);
    $display("NIM_PRESELECT_CONFIG vxm_pipe=%0b pc_row=%0b",PIPELINE,PIPELINE);
    $display("NIM_PRESELECT_PASS cycles=%0d sid=32 route=64 tx=%0d loop=%0d reduce=%0d forward=%0d blocked=%0d",
             ticks,sends,loops,sums,forwards,blocked);
    $finish;
  end
endmodule
