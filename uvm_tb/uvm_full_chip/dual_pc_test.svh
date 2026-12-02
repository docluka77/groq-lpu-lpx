class dual_pc_test extends uvm_test;
  `uvm_component_utils(dual_pc_test)
  virtual groq_full_chip_if v;
  bit [15:0] pc[2][8], remain[2][8];bit halted[2][8];int checks;
  function new(string n,uvm_component p);super.new(n,p);endfunction
  task step(int kind,int step_id);
    groq_vliw_instr_t op;
    for(int c=0;c<2;c++) for(int s=0;s<8;s++) begin
      int k=(kind==7)?(s+c+step_id)%4:kind;
      op='0;
      case(k)
        0: op.icu_op=ICU_NOP;
        1: begin op.icu_op=ICU_JUMP_IMM; op.imm16=(step_id<16)?(16'd1<<((step_id+s+c)%16)):$urandom;end
        2: begin op.icu_op=ICU_NOP_DELAY;op.nop_delay_cnt=(step_id+c+s)%7;end
        3: op.icu_op=ICU_NOTIFY;
        4: op.icu_op=ICU_HALT;
        5: begin op.icu_op=ICU_JUMP_IMM;op.imm16=16'hffff;end
      endcase
      if(c==0)v.chip0_imem_vliw_bundle_i[s]=op;else v.chip1_imem_vliw_bundle_i[s]=op;
      if(!halted[c][s]) begin
        if(remain[c][s]) begin remain[c][s]--;if(!remain[c][s]) pc[c][s]++;end
        else case(op.icu_op)
          ICU_JUMP_IMM: pc[c][s]=op.imm16;
          ICU_HALT: halted[c][s]=1;
          ICU_NOP_DELAY: begin remain[c][s]=op.nop_delay_cnt;if(!remain[c][s]) pc[c][s]++;end
          default: pc[c][s]++;
        endcase
      end
    end
    @(posedge v.clk); #1;
    for(int c=0;c<2;c++) for(int s=0;s<8;s++) begin
      logic [15:0] seen;logic stop;
      seen=c?v.chip1_pc_slice_o[s]:v.chip0_pc_slice_o[s];stop=c?v.chip1_slice_halted_o[s]:v.chip0_slice_halted_o[s];
      if({seen,stop}!=={pc[c][s],halted[c][s]}) `uvm_fatal("PC_MISMATCH",$sformatf("chip=%d slice=%d step=%d expected=%h/%b actual=%h/%b",c,s,step_id,pc[c][s],halted[c][s],seen,stop))
      checks++;
    end
    @(negedge v.clk);
  endtask
  task delayed_barriers();
    groq_vliw_instr_t instruction;
    logic [15:0] observed;
    int waiter, partner;
    // Rotate all slices through waiting and notification on each chip. The
    // barrier's original peer mask must survive the intervening NOP cycles.
    for(int round=0;round<8;round++) begin
      v.rst_n=0; repeat(3) @(negedge v.clk); v.rst_n=1;
      for(int cycle=0;cycle<5;cycle++) begin
        for(int c=0;c<2;c++) begin
          waiter=(round+2*c)%8; partner=(waiter+3)%8;
          for(int s=0;s<8;s++) begin
            instruction='0;
            if(cycle==0 && s==waiter) begin
              instruction.icu_op=ICU_SYNC_BARRIER;
              instruction.sync_mask=8'd1<<partner;
            end
            if(cycle==3 && s==partner) instruction.icu_op=ICU_NOTIFY;
            if(c==0) v.chip0_imem_vliw_bundle_i[s]=instruction;
            else v.chip1_imem_vliw_bundle_i[s]=instruction;
          end
        end
        #1;
        if({v.chip1_barrier_release_pulse_o,v.chip0_barrier_release_pulse_o}!=={2{cycle==3}})
          `uvm_fatal("BARRIER_PULSE",$sformatf("round=%0d cycle=%0d",round,cycle))
        @(posedge v.clk); #1;
        for(int c=0;c<2;c++) for(int s=0;s<8;s++) begin
          waiter=(round+2*c)%8;
          observed=c ? v.chip1_pc_slice_o[s] : v.chip0_pc_slice_o[s];
          if(observed !== 16'(s==waiter ? (cycle<3 ? 0 : cycle-2) : cycle+1))
            `uvm_fatal("BARRIER_PC",$sformatf("chip=%0d slice=%0d cycle=%0d pc=%h",c,s,cycle,observed))
          checks++;
        end
        if(v.chip0_barrier_release_cnt_o!==16'(cycle>=3) ||
           v.chip1_barrier_release_cnt_o!==16'(cycle>=3))
          `uvm_fatal("BARRIER_COUNT","incorrect number of releases")
        @(negedge v.clk);
      end
    end
  endtask
  int sync_cycles;
  task sync_step(icu_op_e opcode,int value,bit enabled,bit notify_peer,
                 bit external_adj,int external_value,int expected0,int expected1);
    groq_vliw_instr_t op,peer;
    logic [63:0] expected_time;
    int expected_skew;
    op='0;peer='0;op.icu_op=opcode;op.imm16=16'(value);op.sync_mask=8'h04;
    op.nop_delay_cnt=2;
    if(notify_peer) peer.icu_op=ICU_NOTIFY;
    v.chip0_icu_enable_i=enabled; v.chip1_icu_enable_i=enabled;
    v.chip0_imem_vliw_bundle_i[SLICE_ICU]=op; v.chip1_imem_vliw_bundle_i[SLICE_ICU]=op;
    v.chip0_imem_vliw_bundle_i[2]=peer; v.chip1_imem_vliw_bundle_i[2]=peer;
    v.chip1_realsync_adj_en_i=external_adj;v.chip1_realsync_adj_val_i=16'(external_value);
    @(posedge v.clk); #1; sync_cycles++;
    for(int c=0;c<2;c++) begin
      expected_skew=c ? expected1 : expected0;
      expected_time=64'(sync_cycles)+64'(expected_skew);
      if(v.chip_aligned_time[c]!==expected_time ||
         v.chip_drift_fault[c]!==((expected_skew>64)||(expected_skew< -64)))
        `uvm_fatal("REALSYNC",$sformatf("chip=%0d cycle=%0d offset=%0d expected_time=%h observed_time=%h drift=%b",c,sync_cycles,expected_skew,expected_time,v.chip_aligned_time[c],v.chip_drift_fault[c]))
    end
    @(negedge v.clk);
  endtask
  task realsync_boundaries();
    v.rst_n=0; v.chip0_imem_vliw_bundle_i='0; v.chip1_imem_vliw_bundle_i='0;
    repeat(3) @(negedge v.clk); v.rst_n=1;
    sync_step(ICU_REALSYNC_ADJ,-65,1,0,0,0,-65,-65);
    sync_step(ICU_REALSYNC_ADJ,-64,1,0,0,0,-64,-64);
    sync_step(ICU_REALSYNC_ADJ,64,1,0,0,0,64,64);
    sync_step(ICU_REALSYNC_ADJ,65,0,0,0,0,64,64);
    sync_step(ICU_NOP_DELAY,0,1,0,0,0,64,64);
    repeat(2) sync_step(ICU_REALSYNC_ADJ,65,1,0,0,0,64,64);
    sync_step(ICU_SYNC_BARRIER,0,1,0,0,0,64,64);
    sync_step(ICU_REALSYNC_ADJ,65,1,0,0,0,64,64);
    sync_step(ICU_REALSYNC_ADJ,65,1,1,0,0,64,64);
    sync_step(ICU_REALSYNC_ADJ,65,1,0,1,-1,65,-1);
    sync_step(ICU_HALT,0,1,0,0,0,65,-1);
    sync_step(ICU_REALSYNC_ADJ,6,1,0,0,0,65,-1);
    // External adjustment remains legal with halted slices.
    sync_step(ICU_REALSYNC_ADJ,6,1,0,1,32767,65,32767);
    sync_step(ICU_REALSYNC_ADJ,6,1,0,1,-32768,65,-32768);
    v.chip1_realsync_adj_en_i=0;
    `uvm_info("REALSYNC_CHECKS",$sformatf("chips=2 updates=%0d",sync_cycles),UVM_LOW)
  endtask
  task run_phase(uvm_phase phase);
    phase.raise_objection(this);
    if(!uvm_config_db#(virtual groq_full_chip_if)::get(this,"","vif",v)) `uvm_fatal("CFG","missing cluster interface")
    repeat(3) begin
      v.rst_n=0;repeat(3) @(negedge v.clk);v.rst_n=1;v.chip0_icu_enable_i=1;v.chip1_icu_enable_i=1;
      foreach(pc[c,s]) begin pc[c][s]=0;halted[c][s]=0;remain[c][s]=0;end
      for(int t=0;t<16;t++)step(1,t);step(5,0);step(0,0);
      for(int t=0;t<180;t++)step(7,t);repeat(8)step(0,0);step(4,0);repeat(4)step(1,0);
    end
    delayed_barriers();
    realsync_boundaries();
    `uvm_info("DUAL_PC_PASS",$sformatf("chips=2 slices_per_chip=8 pc_and_halt_checks=%0d",checks),UVM_NONE)
    phase.drop_objection(this);
  endtask
endclass
