`timescale 1ns/1ps
// Standalone, four-state VCS. Compile groq_mem_bank_claim.sv,
// groq_pcie_c2c_dma.sv and this file with +incdir+rtl -top mem_claim_tb.
// Exercise the chip's request wiring, not an SRAM or a KV retry engine.
module mem_claim_tb;
  localparam int W = 0, E = 1;
  localparam bit [1:0] IMEM = 0, WEST = 1, EAST = 2, BOTH = 3;
  // Expected transactions are hand-scheduled, independent of DUT ready.
  typedef enum bit [2:0] {TRANSFER, BLOCK, BAD_PARITY, GAP_READY, GAP_BLOCKED} event_t;
  logic clk, rst_n;
  logic [15:0] cycle;
  logic [1:0][3:0] op;
  logic [1:0][1:0] primary_bank, dual_bank;
  logic [1:0] issue;
  logic kv_req, kv_side, overlap, icu_on, all_halted, mbist;
  logic [1:0] kv_bank;
  logic desc_valid, payload_valid;
  logic [127:0] desc, payload;
  logic [15:0] parity;
  wire [1:0] dma_hit, kv_hit, kv_fire, bank_block;
  wire [1:0] mem_we;
  wire [1:0][1:0] dma_bank;
  wire [1:0][2:0] mem_addr;
  wire [1:0][127:0] mem_data;
  wire imem_we, desc_ready, ready, busy, stall, parity_err, irq;
  wire [2:0] imem_slice, queued;
  wire [15:0] imem_addr, beats;
  wire [143:0] imem_data;
  wire [7:0] completed;

  for (genvar i = 0; i < 2; i++) begin : gen_side
    groq_mem_bank_claim #(.P_BANKS(4), .P_BANK_ID_W(2)) u_claim (
      .issue_i(issue[i]), .op_i(op[i]), .primary_i(primary_bank[i]),
      .dual_read_i(dual_bank[i]), .dma_bank_i(dma_bank[i]), .kv_bank_i(kv_bank),
      .dma_hit_o(dma_hit[i]), .kv_hit_o(kv_hit[i])
    );
  end

  // Same priority and window connections as groq_lpu_chip_top.
  assign kv_fire[W] = kv_req && !kv_side && !kv_hit[W];
  assign kv_fire[E] = kv_req &&  kv_side && !kv_hit[E];
  assign bank_block = ({2{overlap}} & dma_hit) | kv_fire;
  wire active_window = !overlap && icu_on && !all_halted;
  groq_pcie_c2c_dma #(.P_RING_DEPTH(4), .P_BANK_ID_W(2), .P_MEM_ADDR_W(3)) u_dma (
    .clk(clk), .rst_n(rst_n), .global_cycle_i(cycle),
    .vliw_active_window_i(active_window), .vliw_sram_busy_i(mbist),
    .vliw_sram_w_busy_i(bank_block[W]), .vliw_sram_e_busy_i(bank_block[E]),
    .desc_push_valid_i(desc_valid), .desc_push_data_i(desc),
    .desc_push_ready_o(desc_ready), .full_o(), .empty_o(),
    .head_ptr_o(), .tail_ptr_o(), .desc_count_o(queued),
    .dma_payload_valid_i(payload_valid), .dma_payload_data_i(payload),
    .dma_payload_parity_i(parity), .dma_payload_ready_o(ready),
    .imem_wr_en_o(imem_we), .imem_wr_slice_o(imem_slice),
    .imem_wr_addr_o(imem_addr), .imem_wr_data_o(imem_data),
    .host_mem_w_wr_en_o(mem_we[W]), .host_mem_w_bank_o(dma_bank[W]),
    .host_mem_w_addr_o(mem_addr[W]), .host_mem_w_data_o(mem_data[W]),
    .host_mem_e_wr_en_o(mem_we[E]), .host_mem_e_bank_o(dma_bank[E]),
    .host_mem_e_addr_o(mem_addr[E]), .host_mem_e_data_o(mem_data[E]),
    .dma_busy_o(busy), .dma_window_stall_o(stall),
    .payload_parity_err_o(parity_err), .dma_done_irq_o(irq),
    .completed_desc_cnt_o(completed), .beats_transferred_o(beats)
  );

  // Two-state scoreboard. Address derives from the originally requested
  // transaction and its accepted beat index, never from an observed write.
  bit [1:0] dest;
  bit [2:0] sel;
  bit [15:0] base, upper;
  int unsigned stride, length, idx, total, finished;
  int unsigned writes_w, writes_e, writes_i, stalls, bad, kv_w, kv_e, kv_denied;
  string label;

  function automatic bit [15:0] byte_parity(input bit [127:0] d);
    bit [15:0] p;
    p = '0;
    for (int j = 0; j < 128; j++) p[j/8] ^= d[j];
    return p;
  endfunction

  // The ISA owns a set of banks per hemisphere. A dual read and write
  // can name the same bank. Non-memory control opcodes own no data bank.
  function automatic bit [3:0] occupied(input int side);
    bit [3:0] banks;
    banks = '0;
    if (issue[side]) begin
      case (op[side])
        1,2,3,4: banks[primary_bank[side]] = 1;
        7: begin
          banks[primary_bank[side]] = 1;
          banks[dual_bank[side]] = 1;
        end
        default: banks = 0;
      endcase
    end
    return banks;
  endfunction

  task automatic defaults();
    issue = 0; op = 0; primary_bank = 0; dual_bank = 0;
    kv_req = 0; kv_side = W; kv_bank = 0;
    overlap = 1; icu_on = 1; all_halted = 0; mbist = 0;
  endtask

  task automatic claim(input int side, input logic [3:0] opcode,
                       input logic [1:0] bank, input logic [1:0] rd = 2'bxz);
    issue[side] = 1;
    op[side] = opcode;
    primary_bank[side] = bank;
    dual_bank[side] = rd;
  endtask

  task automatic kv(input bit side, input bit [1:0] bank);
    kv_req = 1;
    kv_side = side;
    kv_bank = bank;
  endtask

  task automatic tick();
    #1;
    clk = 1;
    #1;
    clk = 0;
    cycle++;
    #1;
  endtask

  task automatic check_state(input bit active, input bit done, input bit waiting_desc = 0);
    if ({busy,irq,queued,desc_ready,completed,beats} !==
        {active,done,2'b00,waiting_desc,1'b1,finished[7:0],total[15:0]})
      $fatal(1,"%s c=%0d busy/irq/queued/ready/done/beats got=%b/%b/%d/%b/%d/%d exp=%b/%b/%d/1/%d/%d",
             label,cycle,busy,irq,queued,desc_ready,completed,beats,active,done,waiting_desc,finished,total);
  endtask

  task automatic check_idle_bus();
    if ({ready,stall,parity_err,mem_we,imem_we} !== '0)
      $fatal(1,"%s c=%0d unexpected ready, stall, error or write while inactive",label,cycle);
  endtask

  task automatic burst(input bit [1:0] target, input bit [2:0] bank,
                       input bit [15:0] addr, input bit [7:0] delta, input bit [7:0] n);
    label = "scheduled admission";
    defaults();
    dest = target; sel = bank; base = addr; stride = delta; length = n; idx = 0;
    upper = 16'hae20 + finished;
    // Submit at c, due at c+3. Exactly two ineligible queued cycles.
    desc = {56'h123456789abcde,upper,16'(cycle+3),n,delta,addr,3'b000,bank,target};
    desc_valid = 1;
    payload_valid = 0;
    #1;
    if (desc_ready !== 1 || busy !== 0) $fatal(1,"Unexpected DMA state before push");
    check_idle_bus();
    tick();
    desc_valid = 0;
    repeat (3) begin
      check_state(0,0,1);
      check_idle_bus();
      tick();
    end
    check_state(1,0);
  endtask

  task automatic beat(input string name, input event_t outcome, input bit [1:0] kv_expected = 0);
    bit [1:0] mem_expected;
    bit imem_expected, rd_expected, stall_expected, error_expected;
    bit [15:0] addr;
    bit [127:0] data;
    bit [3:0] occupied_set;
    label = name;
    if (idx >= length) $fatal(1,"%s exceeded planned burst length",label);
    addr = base + idx * stride;
    data = {32'h391a7fc5 ^ total,32'h82e16b00 + finished,32'hfeab520d - idx,32'hcc37a231 + total};
    if (payload_valid && (payload !== data || parity !== byte_parity(data) ||
                          !(outcome inside {TRANSFER,BLOCK})))
      $fatal(1,"%s c=%0d host changed a stalled beat",label,cycle);
    payload = data;
    payload_valid = !(outcome inside {GAP_READY,GAP_BLOCKED});
    parity = byte_parity(data);
    if (outcome == BAD_PARITY) parity[(total+5)%16] ^= 1'b1;
    rd_expected = outcome inside {TRANSFER,BAD_PARITY,GAP_READY};
    stall_expected = outcome == BLOCK;
    error_expected = outcome == BAD_PARITY;
    mem_expected = (outcome == TRANSFER) ? dest : 2'b00;
    imem_expected = outcome == TRANSFER && dest == IMEM;
    #1;
    check_state(1,0);
    for (int side = 0; side < 2; side++) begin
      occupied_set = occupied(side);
      if ({dma_hit[side],kv_hit[side]} !== {occupied_set[sel[1:0]],occupied_set[kv_bank]})
        $fatal(1,"%s c=%0d side=%0d claims=%b dma/kv hit=%b%b",label,cycle,side,occupied_set,dma_hit[side],kv_hit[side]);
      if (dma_bank[side] !== sel[1:0] || mem_addr[side] !== addr[2:0] || mem_data[side] !== data)
        $fatal(1,"%s c=%0d side=%0d DMA bank/addr/data got=%h/%h/%032h exp=%h/%h/%032h",
               label,cycle,side,dma_bank[side],mem_addr[side],mem_data[side],sel[1:0],addr[2:0],data);
    end
    if ({kv_fire,ready,stall,parity_err,mem_we,imem_we} !==
        {kv_expected,rd_expected,stall_expected,error_expected,mem_expected,imem_expected})
      $fatal(1,"%s c=%0d beat=%0d KV/ready/stall/parity/SRAM/IMEM got=%b/%b/%b/%b/%b/%b exp=%b/%b/%b/%b/%b/%b",
             label,cycle,idx,kv_fire,ready,stall,parity_err,mem_we,imem_we,
             kv_expected,rd_expected,stall_expected,error_expected,mem_expected,imem_expected);
    if (imem_addr !== addr || imem_slice !== sel || imem_data !== {upper,data})
      $fatal(1,"%s c=%0d full address or IMEM word mismatch",label,cycle);
    if (|(mem_we & kv_fire)) $fatal(1,"%s simultaneous DMA and KV write on one hemisphere",label);
    writes_w += mem_we[W]; writes_e += mem_we[E]; writes_i += imem_we;
    stalls += stall; bad += parity_err;
    kv_w += kv_fire[W]; kv_e += kv_fire[E];
    if (kv_req && !kv_expected) kv_denied++;
    tick();
    if (outcome == TRANSFER) begin
      total++;
      idx++;
      if (idx == length) finished++;
    end
    check_state(idx < length,idx == length);
    if (outcome != BLOCK) payload_valid = 0;
    defaults();
  endtask

  initial begin
    #10000;
    $fatal(1,"MEM_CLAIM_TIMEOUT c=%0d %s",cycle,label);
  end

  initial begin
    clk = 0; rst_n = 0; cycle = 0; label = "reset";
    defaults();
    desc_valid = 0; desc = 0; payload_valid = 0; payload = 0; parity = 0;
    tick();
    check_state(0,0);
    check_idle_bus();
    rst_n = 1;

    // A stalled transfer is held. Only accepted, good beats change data.
    burst(WEST,2,16'hfffe,5,4);
    claim(W,1,2);
    beat("busy bank with no valid payload",GAP_BLOCKED);
    claim(W,1,2);
    beat("read east owns west bank",BLOCK);
    claim(E,3,2); claim(W,1,1);
    beat("other hemisphere and another local bank",TRANSFER);
    claim(W,7,3,2);
    beat("dual secondary bank conflicts",BLOCK);
    claim(W,7,2,1);
    beat("dual primary bank conflicts",BLOCK);
    claim(W,7,0,1); kv(W,1);
    beat("KV denied at secondary bank, DMA writes bank 2",TRANSFER);
    op[W] = 'x; primary_bank[W] = 'z; dual_bank[W] = 'x;
    beat("idle X/Z fields and no automatic KV replay",TRANSFER);
    mbist = 1; icu_on = 0;
    beat("MBIST holds final beat",BLOCK);
    claim(W,5,2);
    beat("MBIST release with stride configuration",TRANSFER);

    burst(EAST,1,5,3,4);
    claim(E,4,1);
    beat("write west owns east bank",BLOCK);
    claim(E,4,1); issue[E] = 0;
    beat("same instruction suppressed",TRANSFER);
    kv(E,3);
    beat("KV wins the whole east port despite different bank",BLOCK,EAST);
    kv(W,1);
    beat("west KV can coexist with east DMA",TRANSFER,WEST);
    overlap = 0;
    beat("non-overlap active ICU",BLOCK);
    overlap = 0; all_halted = 1;
    beat("all slices halted releases window",TRANSFER);
    beat("valid gap on open port",GAP_READY);
    overlap = 0; icu_on = 0;
    beat("bad parity consumes no address despite ready",BAD_PARITY);
    overlap = 0; icu_on = 0;
    beat("stopped ICU, explicit corrected resubmission",TRANSFER);

    burst(BOTH,3,7,2,4);
    claim(W,3,3);
    beat("broadcast blocked by west only",BLOCK);
    claim(W,1,1); claim(E,2,3);
    beat("broadcast blocked by east only",BLOCK);
    claim(W,7,2,1); claim(E,7,0,1);
    beat("broadcast releases both ports together",TRANSFER);
    kv(E,2);
    beat("east KV prevents partial broadcast",BLOCK,EAST);
    kv(W,2);
    beat("west KV prevents partial broadcast",BLOCK,WEST);
    claim(W,4,2); kv(W,2);
    beat("KV denied at primary bank, broadcast proceeds",TRANSFER);
    mbist = 1; icu_on = 0;
    beat("MBIST blocks both ports",BLOCK);
    overlap = 0;
    beat("window blocks both ports",BLOCK);
    beat("full broadcast after window release",TRANSFER);
    beat("bad broadcast parity",BAD_PARITY);
    claim(W,0,3); claim(E,6,3);
    beat("broadcast resubmission, NOP and sleep reserve no bank",TRANSFER);

    burst(IMEM,6,16'hfffc,11,2);
    overlap = 0; mbist = 1; icu_on = 0;
    beat("IMEM unaffected by SRAM MBIST",TRANSFER);
    overlap = 0; kv(W,2);
    beat("IMEM unaffected by KV and active SRAM window",TRANSFER,WEST);

    // Fifth submission crosses the four-entry ring wrap boundary.
    burst(WEST,0,2,0,1);
    claim(W,7,0,0);
    beat("coincident dual claims",BLOCK);
    claim(W,4'hf,0);
    beat("reserved opcode",TRANSFER);
    tick();
    check_state(0,0);
    check_idle_bus();
    // The counts distinguish accepted DMA beats from physical write strobes.
    // A denied one-cycle KV request is not retried by this wiring.
    if (finished != 5 || total != 15 || writes_w != 9 || writes_e != 8 ||
        writes_i != 2 || stalls != 14 || bad != 2 || kv_w != 3 || kv_e != 2 || kv_denied != 2)
      $fatal(1,"unexpected totals desc=%0d beats=%0d W/E/I=%0d/%0d/%0d stalls=%0d bad=%0d KV=%0d/%0d denied=%0d",
             finished,total,writes_w,writes_e,writes_i,stalls,bad,kv_w,kv_e,kv_denied);
    $display("MEM_CLAIM_PASS descriptors=%0d beats=%0d writes_w=%0d writes_e=%0d writes_i=%0d stalls=%0d parity=%0d kv_w=%0d kv_e=%0d kv_denied=%0d",
             finished,total,writes_w,writes_e,writes_i,stalls,bad,kv_w,kv_e,kv_denied);
    $finish;
  end
endmodule
