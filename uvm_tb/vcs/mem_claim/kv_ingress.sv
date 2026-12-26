`timescale 1ns/1ps
// Standalone, four-state test. Compile with the RTL entries from
// chip_commercial/sources.f and -top kv_ingress_tb. No UVM or force.
`ifndef KV_TEST_LANES
`define KV_TEST_LANES 1
`endif
module kv_ingress_tb;
  localparam int LANES = `KV_TEST_LANES;
  localparam logic [11:0] CTRL = 12'h008, OBS = 12'h05c, LPX = 12'h070;
  localparam logic [31:0] IDLE = 32'h1c, RUN = 32'h1d, SLEEP2 = 32'h4001c;
  // FWHT, NVFP4 with automatic promotion at biased exponent 130, overlap.
  localparam logic [31:0] CFG_W = 32'h822b, CFG_E = 32'h826b;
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

  // DMA loads only IMEM. Check every host port at the write edge, then
  // sample both fabric paths with the same latency as the SL0 monitor.
  wire [1:0] host_we [0:LANES-1];
  wire [132:0] host_word [0:LANES-1][0:1];
  logic [128:0] row_east [0:LANES-1], row_west [0:LANES-1];
  for (genvar i = 0; i < LANES; i++) begin : gen_probes
    assign host_we[i] = {dut.gen_superlane[i].u_lpu_core.host_mem_e_wr_en_i,
                         dut.gen_superlane[i].u_lpu_core.host_mem_w_wr_en_i};
    assign host_word[i][0] = {dut.gen_superlane[i].u_lpu_core.host_mem_w_bank_i,
                              dut.gen_superlane[i].u_lpu_core.host_mem_w_addr_i,
                              dut.gen_superlane[i].u_lpu_core.host_mem_w_data_i};
    assign host_word[i][1] = {dut.gen_superlane[i].u_lpu_core.host_mem_e_bank_i,
                              dut.gen_superlane[i].u_lpu_core.host_mem_e_addr_i,
                              dut.gen_superlane[i].u_lpu_core.host_mem_e_data_i};
    always @(posedge clk) begin
      row_east[i] <= {dut.gen_superlane[i].ev_sl[2][0], dut.gen_superlane[i].ed_sl[2][0]};
      row_west[i] <= {dut.gen_superlane[i].wv_sl[6][0], dut.gen_superlane[i].wd_sl[6][0]};
    end
  end

  // A signed Walsh row maps to one nonzero coefficient under H16/4.
  // Even rows use +/-1 -> +/-4 (NVFP4 exponent 3, scale 126).
  // Odd rows use +/-2 -> +/-8 (threshold equality, MXINT8, scale 131).
  function automatic bit [127:0] expected_word(input bit [4:0] tag);
    bit [127:0] result;
    int lane;
    lane = tag[3:0];
    result = 0;
    if (tag[0])
      result[8*lane +: 8] = tag[4] ? 8'hc0 : 8'h40;
    else begin
      result[4*lane +: 4] = {tag[4],3'b110};
      result[127:64] = result[63:0];
    end
    return result;
  endfunction

  bit [4:0] drive_tag;
  task automatic present(input bit [4:0] tag, input bit [1:0] b, input bit [2:0] a);
    drive_tag = tag;
    for (int j = 0; j < 16; j++) begin
      samples[16*j +: 16] = tag[0] ? 16'h4000 : 16'h3f80;
      samples[16*j+15] = tag[4] ^ (^(tag[3:0] & j[3:0]));
    end
    bank = b;
    addr = a;
    in_valid = 1;
  endtask

  typedef struct packed {
    bit [31:0] born;
    bit [4:0] tag;
    bit [1:0] bank;
    bit [2:0] addr;
    bit east;
  } block_t;
  block_t blocks [0:63];
  int unsigned cyc, tail, head, next_out, committed, flushed, outputs_seen;
  int unsigned blocked_cycles, input_stalls, readbacks, simultaneous;
  bit [31:0] ctrl_model;
  bit hemi, west_loop, live;
  string scenario;

  // Inputs are held throughout a manual clock. Check write strobes at
  // the actual SRAM edge, then combinational outputs after NBA updates.
  task automatic tick();
    bit fire, can_write, cfg_write, flush_now, due;
    bit [1:0] expected_we;
    block_t h;
    #2;
    cfg_write = psel && penable && pwrite;
    flush_now = cfg_write && paddr == CTRL && pwdata[1];
    if (psel && penable && {pready,pslverr} !== 2'b10)
      $fatal(1,"%s c=%0d APB failure addr=%h",scenario,cyc,paddr);
    // First presentation to SRAM is N+4, even if older blocks are queued.
    for (int j = head; j < tail; j++)
      if (blocks[j].born + 4 == cyc) blocks[j].east = hemi;
    h = blocks[head];
    due = head < tail && cyc >= h.born + 4;
    can_write = due && !ctrl_model[5] && !ctrl_model[16+h.bank] &&
                !(west_loop && ctrl_model[0] && !h.east && h.bank == 0);
    expected_we = can_write ? (h.east ? 2'b10 : 2'b01) : 2'b00;
    for (int i = 0; i < LANES; i++) begin
      if (rst_n && host_we[i] !== expected_we)
        $fatal(1,"%s c=%0d SL=%0d head=%0d host WE exp=%b got=%b",scenario,cyc,i,head,expected_we,host_we[i]);
      if (can_write && host_word[i][h.east] !== {h.bank,h.addr,expected_word(h.tag)})
        $fatal(1,"%s c=%0d SL=%0d wrong SRAM word tag=%0d got=%h",
               scenario,cyc,i,h.tag,host_word[i][h.east]);
    end
    if (live && in_valid) begin
      if ($isunknown(ready) || ((tail-head < 5) && !ready) ||
          ((tail-head == 5) && !can_write && ready))
        $fatal(1,"%s c=%0d ready=%b outstanding=%0d write=%b",scenario,cyc,ready,tail-head,can_write);
    end
    fire = in_valid && ready;
    if (in_valid && !fire) input_stalls++;
    if (due && !can_write) blocked_cycles++;
    if (can_write && fire) simultaneous++;
    if (can_write) begin
      head++;
      committed++;
    end
    if (fire) begin
      if (!live || tail >= 64 || tail-head >= 5) $fatal(1,"Invalid acceptance c=%0d",cyc);
      blocks[tail] = {cyc,drive_tag,bank,addr,1'b0};
      tail++;
    end
    clk = 1;
    #2;
    if (cfg_write && paddr == LPX) hemi = pwdata[6];
    if (cfg_write && paddr == CTRL) ctrl_model = pwdata;
    if (flush_now) begin
      live = 0;
      flushed += tail-head;
      head = tail;
      next_out = tail;
    end
    if (pending !== (head != tail))
      $fatal(1,"%s c=%0d pending=%b expected outstanding=%0d",scenario,cyc,pending,tail-head);
    if (out_valid !== (next_out < tail && blocks[next_out].born + 3 == cyc))
      $fatal(1,"%s c=%0d unexpected quantizer timing valid=%b next=%0d",scenario,cyc,out_valid,next_out);
    if (out_valid) begin
      h = blocks[next_out];
      if (quant !== expected_word(h.tag) || promoted !== h.tag[0] ||
          scale !== (h.tag[0] ? 8'd131 : 8'd126))
        $fatal(1,"%s c=%0d tag=%0d got vec=%032h scale=%d promote=%b exp vec=%032h",
               scenario,cyc,h.tag,quant,scale,promoted,expected_word(h.tag));
      next_out++;
      outputs_seen++;
    end
    if (live && (faults & 13'h50f) !== 0)
      $fatal(1,"%s c=%0d SRAM, collision, parity or PC fault=%h",scenario,cyc,faults);
    clk = 0;
    cyc++;
    #1;
  endtask

  task automatic csr(input bit [11:0] reg_addr, input bit [31:0] value, input bit wr = 1);
    psel = 1; penable = 0; pwrite = wr; paddr = reg_addr; pwdata = value;
    tick();
    penable = 1;
    #1;
    if (!wr && prdata !== value)
      $fatal(1,"%s APB addr=%h exp=%h got=%h",scenario,reg_addr,value,prdata);
    tick();
    psel = 0; penable = 0; pwrite = 0;
  endtask

  task automatic restart();
    csr(CTRL,IDLE | 2);
    repeat (3) tick();
    if (pending !== 0 || out_valid !== 0) $fatal(1,"soft reset did not flush KV");
    csr(CTRL,IDLE);
    repeat (5) tick();
    live = 1;
    west_loop = 0;
  endtask

  task automatic send_now(input bit [4:0] tag, input bit [1:0] b, input bit [2:0] a);
    int old_tail;
    old_tail = tail;
    present(tag,b,a);
    tick();
    if (tail != old_tail+1) $fatal(1,"%s c=%0d II=1 failed for tag=%0d",scenario,cyc,tag);
    in_valid = 0;
  endtask

  task automatic drain();
    repeat (20) begin
      if (head == tail) break;
      tick();
    end
    if (pending !== 0 || head != tail || next_out != tail)
      $fatal(1,"%s drain timeout head=%0d tail=%0d",scenario,head,tail);
    repeat (2) tick();
  endtask

  // Load actual 144-bit instructions via public DMA, including upper bits.
  task automatic instruction(input bit [2:0] slice, input bit [2:0] row,
                             input bit [3:0] icu, input bit [3:0] memop = 0,
                             input bit [4:0] loc = 0, input bit [15:0] imm = 0);
    bit [143:0] word;
    word = '0;
    word[143:140] = {1'b0,slice};
    word[139:136] = icu;
    word[135:132] = memop;
    word[96] = memop == 2;
    word[60:56] = loc;
    word[31:16] = imm;
    descriptor = '0;
    descriptor[4:2] = slice;
    descriptor[10:8] = row;
    descriptor[39:32] = 8'd1;
    descriptor[71:56] = word[143:128];
    dv = 1;
    #1;
    if (dr !== 1) $fatal(1,"Descriptor port unavailable");
    tick();
    dv = 0;
    payload = word[127:0];
    for (int j = 0; j < 16; j++) parity[j] = ^payload[8*j +: 8];
    pv = 1;
    repeat (10) begin
      if (pr === 1) break;
      tick();
    end
    if (pr !== 1) $fatal(1,"IMEM DMA timeout");
    tick();
    pv = 0;
  endtask

  // The array retains data through core reset. Start a fresh program for
  // each side and capture one fabric hop from MEM_W (1) or MEM_E (7).
  task automatic read_rows(input bit east, input bit [1:0] b, input int n, input int first_tag);
    int count;
    bit [2:0] source;
    logic [127:0] observed;
    if (head != tail || n > 7) $fatal(1,"Invalid readback precondition");
    restart();
    source = east ? 7 : 1;
    for (int s = 0; s < 8; s++)
      if (s != source) instruction(s,0,6);
    for (int a = 0; a < n; a++)
      instruction(source,a,0,east ? 2 : 1,{b,a[2:0]});
    instruction(source,n,6);
    csr(OBS,east ? 6 : 2);
    csr(CTRL,RUN);
    count = 0;
    repeat (20) begin
      tick();
      for (int i = 0; i < LANES; i++) begin
        if ((east ? row_west[i][128] : row_east[i][128]) !== (east ? west_v : east_v))
          $fatal(1,"%s SL=%0d read-valid divergence",scenario,i);
      end
      if (east ? west_v : east_v) begin
        for (int i = 0; i < LANES; i++)
          if ((east ? row_west[i] : row_east[i]) !== {1'b1, expected_word(first_tag+count)})
            $fatal(1,"%s SL=%0d incorrect broadcast readback at row %0d",scenario,i,count);
        observed = east ? west_data : east_data;
        if (count >= n || observed !== expected_word(first_tag+count))
          $fatal(1,"%s east=%b b=%d row=%d got=%032h exp=%032h",
                 scenario,east,b,count,observed,expected_word(first_tag+count));
        count++;
        readbacks++;
      end
    end
    if (count != n || halted !== 8'hff)
      $fatal(1,"%s east=%b read count=%0d exp=%0d halted=%h",scenario,east,count,n,halted);
    csr(CTRL,IDLE);
  endtask

  task automatic conflict_loop(input bit sleep_insn, input int first_tag);
    restart();
    csr(LPX,CFG_W);
    for (int s = 0; s < 8; s++)
      if (s != 1) instruction(s,0,6);
    if (sleep_insn) begin
      // The immediate doubles as mask[0]. Jump to row 1 and repeat there.
      instruction(1,0,4,6,0,1);
      instruction(1,1,4,6,0,1);
    end else begin
      instruction(1,0,4,1,0,0); // read west bank 0 row 0, then jump to itself
    end
    west_loop = 1;
    csr(CTRL,RUN);
    repeat (4) tick();
    send_now(first_tag,0,0);
    send_now(first_tag+1,0,1);
    repeat (8) tick();
    if (tail-head != 2) $fatal(1,"Expected both writes to be blocked");
    csr(CTRL,IDLE);
    drain();
    read_rows(0,0,2,first_tag);
  endtask

  initial begin
    #50000;
    $fatal(1,"KV ingress timeout: %s cycle=%0d",scenario,cyc);
  end

  initial begin
    int before_stall;
    clk = 0; rst_n = 0; ctrl_model = IDLE;
    psel = 0; penable = 0; pwrite = 0; paddr = 0; pwdata = 0;
    dv = 0; pv = 0; descriptor = 0; payload = 0; parity = 0;
    in_valid = 0; bank = 0; addr = 0; samples = 0;
    scenario = "startup";
    repeat (5) tick();
    rst_n = 1;
    repeat (6) tick();
    live = 1;

    scenario = "full rate";
    csr(LPX,CFG_W);
    for (int i = 0; i < 12; i++) send_now(i,0,i%6);
    drain();
    csr(12'h080,12,0);
    csr(12'h084,6,0);
    read_rows(0,0,6,6);

    scenario = "full queue and HEMI change";
    csr(CTRL,SLEEP2);
    for (int i = 0; i < 5; i++) send_now(12+i,2,i);
    before_stall = tail;
    present(17,2,0); // hold the sixth block across backpressure and APB writes
    repeat (9) tick();
    csr(LPX,CFG_E);
    csr(CTRL,IDLE);
    if (tail != before_stall || tail-head != 5) $fatal(1,"Blocked queue lost its five credits");
    repeat (3) begin
      tick();
      if (tail != before_stall) break;
    end
    if (tail != before_stall+1) $fatal(1,"No acceptance after bank wakeup");
    in_valid = 0;
    for (int i = 1; i < 5; i++) send_now(17+i,2,i);
    drain();
    csr(12'h080,22,0);
    csr(12'h084,11,0);
    read_rows(0,2,5,12);
    read_rows(1,2,5,17);

    scenario = "MBIST owns arrays";
    send_now(22,1,0);
    send_now(23,1,1);
    csr(CTRL,IDLE | 32'h20); // asserted just before the first SRAM attempt
    repeat (12) tick();
    csr(LPX,CFG_W);
    csr(CTRL,IDLE);
    drain();
    read_rows(1,1,2,22);

    scenario = "VLIW sleep";
    conflict_loop(1,24);
    scenario = "VLIW read claim";
    conflict_loop(0,26);

    scenario = "HEMI sampled between input and write";
    send_now(28,3,0);
    csr(LPX,CFG_E); // changes at N+2, in time for the N+4 presentation
    drain();
    read_rows(1,3,1,28);

    scenario = "soft reset cancels queued and in-flight blocks";
    csr(CTRL,SLEEP2);
    for (int i = 0; i < 5; i++) send_now(i,2,i);
    restart();
    repeat (10) tick();
    if (flushed != 5 || pending !== 0) $fatal(1,"Unexpected reset cancellation count %d",flushed);
    send_now(31,2,0);
    drain();
    read_rows(1,2,1,31);
    if (tail != 35 || committed != 30 || flushed != 5 || readbacks != 24 ||
        input_stalls < 9 || simultaneous < 8 || blocked_cycles == 0)
      $fatal(1,"Coverage totals inconsistent: in=%0d writes=%0d flush=%0d readbacks=%0d stalls=%0d overlap=%0d",
             tail,committed,flushed,readbacks,input_stalls,simultaneous);
    $display("KV_LANES_PASS lanes=%0d readbacks=%0d",LANES,LANES*readbacks);
    $display("KV_INGRESS_PASS accepted=%0d quantized=%0d committed=%0d flushed=%0d readbacks=%0d stalled_input=%0d blocked_write=%0d simultaneous_in_write=%0d",
             tail,outputs_seen,committed,flushed,readbacks,input_stalls,blocked_cycles,simultaneous);
    $finish;
  end
endmodule
