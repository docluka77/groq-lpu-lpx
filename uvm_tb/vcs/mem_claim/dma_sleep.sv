`timescale 1ns/1ps
// Standalone, four-state test. Compile with the RTL entries from
// chip_commercial/sources.f and -top dma_sleep_tb. No UVM or force.
`ifndef KV_TEST_LANES
`define KV_TEST_LANES 1
`endif
module dma_sleep_tb;
  localparam int LANES = `KV_TEST_LANES;
  localparam logic [11:0] CTRL = 12'h008, OBS = 12'h05c, LPX = 12'h070;
  localparam logic [31:0] IDLE = 32'h1c, RUN = 32'h1d, SLEEP2 = 32'h4001c;
  // FWHT, NVFP4 with automatic promotion at biased exponent 130, overlap.
  localparam logic [31:0] CFG_W = 32'h822b;
  logic clk, rst_n, psel, penable, pwrite;
  logic [11:0] paddr;
  logic [31:0] pwdata;
  wire [31:0] prdata;
  wire pready, pslverr;
  logic dv, pv;
  logic [127:0] descriptor, payload;
  logic [15:0] parity;
  wire dr, pr;
  logic in_valid;
  logic [255:0] samples;
  logic [1:0] bank;
  logic [2:0] addr;
  wire ready, pending, out_valid, promoted;
  wire [127:0] quant, east_data, west_data;
  wire [7:0] scale, halted;
  wire east_v, west_v;
  wire [12:0] faults;

  groq_lpu_chip_top #(
    .P_NUM_SUPERLANES(LANES), .P_MEM_BANKS(4), .P_MEM_BANK_ID_W(2),
    .P_MEM_ADDR_W(3), .P_IMEM_DEPTH(8), .P_ENABLE_LPX_ENGINES(1),
    .P_ENABLE_AXIS_CDC(0)
  ) dut (
    .clk(clk), .rst_n(rst_n), .scan_mode_i(1'b0),
    .csr_psel_i(psel), .csr_penable_i(penable), .csr_pwrite_i(pwrite),
    .csr_paddr_i(paddr), .csr_pwdata_i(pwdata), .csr_prdata_o(prdata),
    .csr_pready_o(pready), .csr_pslverr_o(pslverr), .irq_o(),
    .dma_desc_push_valid_i(dv), .dma_desc_push_data_i(descriptor),
    .dma_desc_push_ready_o(dr), .dma_payload_valid_i(pv),
    .dma_payload_data_i(payload), .dma_payload_parity_i(parity),
    .dma_payload_ready_o(pr), .dma_superlane_mask_i(8'hff),
    .s_axis_aclk(clk), .s_axis_aresetn(rst_n), .s_axis_tvalid(1'b0),
    .s_axis_tready(), .s_axis_tdata('0), .s_axis_tkeep('0),
    .s_axis_tlast(1'b0), .s_axis_tuser('0),
    .kv_in_valid_i(in_valid), .kv_in_ready_o(ready), .kv_pending_o(pending),
    .kv_in_lo_i(samples[127:0]), .kv_in_hi_i(samples[255:128]),
    .kv_in_bank_i(bank), .kv_in_addr_i(addr),
    .kv_out_valid_o(out_valid), .kv_out_vec_o(quant),
    .kv_out_scale_o(scale), .kv_out_autoprom_o(promoted),
    .dot_valid_i(1'b0), .dot_accum_en_i(1'b0), .dot_accum_clear_i(1'b0),
    .dot_act_scale_i('0), .dot_wt_scale_i('0), .dot_act_stream_i('0),
    .dot_wt_stream_i('0), .dot_valid_o(), .dot_fp32_o(), .dot_accum_o(),
    .spec_valid_i(1'b0), .spec_logits_i('0), .spec_token_ids_i('0),
    .spec_rng_seed_step_i(1'b0), .spec_tree_parent_i('0),
    .spec_tree_draft_prob_i('0), .spec_tree_target_prob_i('0),
    .spec_tree_rand_u_i('0), .spec_tree_draft_tok_i('0), .spec_bonus_tok_i('0),
    .spec_valid_o(), .spec_selected_tok_o(), .spec_total_emitted_o(),
    .spec_committed_toks_o(), .spec_kv_advance_o(),
    .c2c_rx_ts1_seen_i(1'b1), .c2c_rx_ts2_seen_i(1'b1),
    .c2c_deskew_done_i(1'b1), .c2c_retrain_req_i(1'b0), .c2c_nack_req_i(1'b0),
    .c2c_nack_seq_i('0), .c2c_rx_tx_timestamp_i('0), .c2c_rx_crc8_i('0),
    .phy_rx_valid_i(1'b0), .phy_rx_frame_i('0), .phy_tx_valid_o(),
    .phy_tx_frame_o(), .c2c_link_up_o(), .c2c_replay_active_o(),
    .c2c_nack_req_o(), .c2c_nack_seq_o(),
    .obs_east_valid_o(east_v), .obs_east_data_o(east_data),
    .obs_west_valid_o(west_v), .obs_west_data_o(west_data),
    .slice_halted_o(halted), .fault_flags_o(faults),
    .droop_bleed_mask_o(), .emerg_throttle_o()
  );

  // Compare at the final LPU host ports, before the active SRAM edge.
  // The readbacks below are independent of these probes.
  wire [1:0] writes = {dut.gen_superlane[0].u_lpu_core.host_mem_e_wr_en_i,
                       dut.gen_superlane[0].u_lpu_core.host_mem_w_wr_en_i};
  localparam bit [1:0] IMEM = 0, W = 1, E = 2, BOTH = 3;
  int cycles, held, accepted, reads;

  function automatic bit [127:0] value(input int tag);
    // Uniform BF16 +1 or -1 maps via H16/4 to one NVFP4 coefficient.
    if (tag == 8) return {2{64'h6}};
    if (tag == 9) return {2{64'he}};
    return {32'h1234_abc0 | tag, ~tag, tag, 32'hfeed_1234 ^ tag};
  endfunction

  task automatic tick(input bit block_dma = 0, input bit kv_writes = 0);
    bit [1:0] want;
    #2;
    if (psel && penable && {pready,pslverr} !== 2'b10) $fatal(1,"APB addr=%h",paddr);
    if (dv && dr !== 1) $fatal(1,"descriptor rejected");
    if (pv && pr !== !block_dma)
      $fatal(1,"cycle %0d target=%b ready=%b expected=%b",cycles,descriptor[1:0],pr,!block_dma);
    want = (pv && !block_dma) ? descriptor[1:0] : IMEM;
    if (kv_writes) want |= W;
    if (rst_n && writes !== want)
      $fatal(1,"cycle %0d host strobes %b expected %b",cycles,writes,want);
    if (pv && block_dma) held++;
    if (pv && !block_dma && descriptor[1:0] != IMEM) accepted++;
    clk = 1;
    #2;
    if (rst_n && (faults & 13'h50f) !== 0) $fatal(1,"cycle %0d fault %h",cycles,faults);
    clk = 0;
    cycles++;
    #1;
  endtask

  task automatic csr(input bit [11:0] reg_addr, input bit [31:0] data, input bit blocked = 0);
    psel = 1; penable = 0; pwrite = 1; paddr = reg_addr; pwdata = data;
    tick(blocked);
    penable = 1;
    tick(blocked);  // Previous CTRL is still in force at the APB completion edge.
    psel = 0; penable = 0; pwrite = 0;
  endtask

  task automatic start_dma(input bit [1:0] target, input bit [2:0] sel, row,
                           input bit [7:0] length, input bit [15:0] upper = 0);
    descriptor = '0;
    descriptor[1:0] = target;
    descriptor[4:2] = sel;
    descriptor[10:8] = row;
    descriptor[31:24] = 1;
    descriptor[39:32] = length;
    descriptor[71:56] = upper;
    dv = 1; tick();
    dv = 0; tick(); // descriptor pop
  endtask

  task automatic present(input bit [127:0] data);
    payload = data;
    for (int b=0; b<16; b++) parity[b] = ^data[8*b+:8];
    pv = 1;
  endtask

  task automatic send(input bit [127:0] data);
    present(data);
    tick();
    pv = 0;
  endtask

  task automatic instruction(input bit [2:0] slice, row, input bit [3:0] icu,
                             input bit [3:0] op = 0, input bit [4:0] loc = 0,
                             input bit [15:0] imm = 0);
    bit [143:0] word;
    word = '0;
    word[143:140] = {1'b0,slice};
    word[139:136] = icu;
    word[135:132] = op;
    word[96] = op == 2;
    word[60:56] = loc;
    word[31:16] = imm;
    start_dma(IMEM,slice,row,1,word[143:128]);
    send(word[127:0]);
  endtask

  task automatic audit(input bit east, input bit [1:0] b, input int count, first);
    int seen;
    bit [2:0] source;
    logic [127:0] observed;
    // Reset the PC and IMEM. The normal array rows retain their contents.
    csr(CTRL,IDLE | 2);
    repeat (3) tick();
    csr(CTRL,IDLE);
    repeat (5) tick();
    source = east ? 7 : 1;
    for (int s=0; s<8; s++) if (s != source) instruction(s,0,6);
    for (int i=0; i<count; i++) instruction(source,i,0,east ? 2 : 1,{b,i[2:0]});
    instruction(source,count,6);
    csr(OBS,east ? 6 : 2);
    csr(CTRL,RUN);
    seen = 0;
    repeat (16) begin
      tick();
      if (east ? west_v : east_v) begin
        observed = east ? west_data : east_data;
        if (seen >= count || observed !== value(first+seen))
          $fatal(1,"east=%d bank=%d row=%d got=%h expected=%h",east,b,seen,observed,value(first+seen));
        seen++;
        reads++;
      end
    end
    if (seen != count || halted !== 8'hff) $fatal(1,"read count=%d expected=%d",seen,count);
    csr(CTRL,IDLE);
  endtask

  initial begin
    clk = 0; rst_n = 0; psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;
    dv = 0; pv = 0; descriptor = 0; payload = 0; parity = 0;
    in_valid = 0; samples = 0; bank = 3; addr = 0;
    repeat (4) tick();
    rst_n = 1;
    repeat (6) tick();
    csr(LPX,CFG_W);

    // March retains both SRAM ports even after DONE, until CTRL[5] clears.
    csr(CTRL,IDLE | 32'h20);
    start_dma(BOTH,0,0,2);
    present(value(1));
    repeat (90) tick(1);
    psel = 1; paddr = 12'h00c; tick(1);
    penable = 1;
    #1;
    if (prdata[13:11] !== 3'b011) $fatal(1,"expected healthy MBIST done and DMA busy");
    tick(1);
    psel = 0; penable = 0;
    csr(CTRL,IDLE,1);
    tick(); pv = 0;
    send(value(2));

    // Put bank 2 to sleep in the middle of a burst, hold the second beat.
    start_dma(BOTH,2,0,2);
    send(value(4));
    csr(CTRL,SLEEP2);
    present(value(5));
    repeat (4) tick(1);
    csr(CTRL,IDLE,1);
    tick(); pv = 0;

    // Only the west bank sleeps. Broadcast must stay atomic on both sides.
    for (int s=0; s<8; s++) if (s != 1) instruction(s,0,6);
    instruction(1,0,4,6,0,1);
    instruction(1,1,4,6,0,1);
    csr(CTRL,RUN);
    start_dma(BOTH,0,2,1);
    present(value(3));
    repeat (4) tick(1);
    csr(CTRL,IDLE,1);
    tick(); pv = 0;

    // Place one west KV commit exactly on each DMA payload edge. Different
    // banks still share the west host port. East can transfer concurrently.
    for (int side=0; side<2; side++) begin
      start_dma(side ? E : W,1,0,1);
      samples = side ? {16{16'hbf80}} : {16{16'h3f80}};
      addr = side;
      in_valid = 1;
      #1;
      if (ready !== 1) $fatal(1,"unexpected KV backpressure");
      tick(); in_valid = 0;
      repeat (3) tick();
      if (out_valid !== 1 || pending !== 1 || quant !== value(8+side))
        $fatal(1,"KV not due at expected edge");
      present(value(6+side));
      tick(!side,1);
      if (pending !== 0) $fatal(1,"KV not committed");
      if (!side) tick();
      pv = 0;
    end

    for (int side=0; side<2; side++) begin
      audit(side,0,3,1);
      audit(side,2,2,4);
      audit(side,1,1,6+side);
    end
    audit(0,3,2,8);
    if (reads != 14 || accepted != 7 || held != 107)
      $fatal(1,"unexpected accounting read=%0d accepted=%0d held=%0d",reads,accepted,held);
    $display("DMA_SLEEP_PASS accepted=%0d held=%0d readbacks=%0d kv=2",accepted,held,reads);
    $finish;
  end
endmodule
