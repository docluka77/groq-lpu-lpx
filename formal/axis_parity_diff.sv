// Side-by-side AXI bridge simulation. Sample handshakes before the NBA update,
// and compare both sets of output ports again after the update.
`timescale 1ns/1ps

module axis_parity_case #(parameter bit ASYNC = 1) (output bit done);
  bit host_clk, core_clk, core_rst_n, s_axis_aresetn;
  always #4 host_clk = !host_clk;
  always #5 core_clk = !core_clk;
  // Asynchronous rising edges occur at even and odd ns respectively.
  wire s_axis_aclk = ASYNC ? host_clk : core_clk;
  bit s_axis_tvalid, s_axis_tlast;
  bit [127:0] s_axis_tdata;
  bit [15:0] s_axis_tkeep;
  bit [1:0] s_axis_tuser;

  function automatic bit [31:0] advance(input bit [31:0] v);
    v ^= v << 13;
    v ^= v >> 17;
    return v ^ (v << 5);
  endfunction
  bit [31:0] rng = 32'h350b4d81;
  bit [31:0] pressure = 32'h45ab67d1;
  always @(negedge core_clk) pressure <= advance(pressure);
  typedef enum bit [1:0] {OPEN, RANDOM_READY, STOP, HEADERS} policy_t;
  policy_t policy = OPEN;
  wire dma_desc_push_ready_i = policy == RANDOM_READY ? pressure[0] :
                               (policy == OPEN || policy == HEADERS);
  wire dma_payload_ready_i = policy == RANDOM_READY ? pressure[7] : policy == OPEN;

  typedef struct packed {
    logic ready, desc, payload, full, empty;
    logic [127:0] desc_data, payload_data;
    logic [15:0] parity, pkts, beats;
  } ports_t;
  wire ports_t old_o, new_o;

  groq_axis_dma_bridge_ref #(.P_ASYNC_CDC(ASYNC), .P_FIFO_ADDR_W(3)) original (
    .s_axis_tready(old_o.ready), .dma_desc_push_valid_o(old_o.desc),
    .dma_desc_push_data_o(old_o.desc_data), .dma_payload_valid_o(old_o.payload),
    .dma_payload_data_o(old_o.payload_data), .dma_payload_parity_o(old_o.parity),
    .cdc_fifo_full_o(old_o.full), .cdc_fifo_empty_o(old_o.empty),
    .axis_pkts_rx_o(old_o.pkts), .axis_beats_rx_o(old_o.beats), .*
  );
  groq_axis_dma_bridge #(.P_ASYNC_CDC(ASYNC), .P_FIFO_ADDR_W(3)) dut (
    .s_axis_tready(new_o.ready), .dma_desc_push_valid_o(new_o.desc),
    .dma_desc_push_data_o(new_o.desc_data), .dma_payload_valid_o(new_o.payload),
    .dma_payload_data_o(new_o.payload_data), .dma_payload_parity_o(new_o.parity),
    .cdc_fifo_full_o(new_o.full), .cdc_fifo_empty_o(new_o.empty),
    .axis_pkts_rx_o(new_o.pkts), .axis_beats_rx_o(new_o.beats), .*
  );

  typedef struct packed {
    bit [1:0] user;
    bit last;
    bit [127:0] data;
  } beat_t;
  beat_t fifo[$];
  bit header = 1, checking, corrupt;
  bit [15:0] packets, beats;
  int unsigned sent, popped, dropped, faults, injected, forced_desc, partial;
  int unsigned host_stalls, desc_stalls, payload_stalls, consecutive, longest;
  int unsigned core_edges, host_edges;

  function automatic bit [15:0] parity(input bit [127:0] data);
    bit [15:0] p;
    p = 0;
    for (int j = 0; j < 128; j++) p[j/8] ^= data[j];
    return p;
  endfunction

  task automatic compare_ports();
    ports_t expected;
    expected = old_o;
    if (corrupt) begin
      // Both data ports expose the FIFO head regardless of the packet type.
      expected.desc_data[37] = ~old_o.desc_data[37];
      expected.payload_data[37] = ~old_o.payload_data[37];
    end
    if ($isunknown(old_o) || new_o !== expected)
      $fatal(1, "AXIS_PORTS async=%b time=%t expected=%h got=%h", ASYNC, $time, expected, new_o);
    if ({new_o.pkts,new_o.beats} !== {packets,beats})
      $fatal(1, "AXIS_COUNTERS async=%b time=%t pkts=%d beats=%d", ASYNC, $time, packets, beats);
  endtask

  // Capture only external AXI handshakes. The bypass has no storage.
  always @(posedge s_axis_aclk) if (checking && !done) begin
    host_edges++;
    if (ASYNC) compare_ports();
    if (core_rst_n && s_axis_tvalid) begin
      if (new_o.ready) begin
        if (ASYNC) begin
          fifo.push_back({s_axis_tuser,s_axis_tlast,s_axis_tdata});
          if (fifo.size() > 8) $fatal(1, "AXIS_OVERFLOW");
        end
        sent++;
        if (s_axis_tkeep != 16'hffff) partial++;
      end else host_stalls++;
    end
    #20ps;
    if (ASYNC) compare_ports();
  end

  always @(posedge core_clk) if (checking && !done) begin : consume
    beat_t b;
    bit desc, ready, taken;
    bit [15:0] p;
    core_edges++;
    compare_ports();
    taken = 0;
    if (core_rst_n) begin
      if (new_o.empty !== !(new_o.desc || new_o.payload))
        $fatal(1, "AXIS_EMPTY async=%b time=%t", ASYNC, $time);
      if (!ASYNC && (new_o.empty != !s_axis_tvalid || new_o.full != !new_o.ready))
        $fatal(1, "AXIS_BYPASS_FLAGS");
      if (new_o.desc || new_o.payload) begin
        if (ASYNC) begin
          if (!fifo.size()) $fatal(1, "AXIS_GHOST time=%t", $time);
          b = fifo[0];
        end else b = {s_axis_tuser,s_axis_tlast,s_axis_tdata};
        desc = header || b.user[0];
        ready = desc ? dma_desc_push_ready_i : dma_payload_ready_i;
        if (!ASYNC && new_o.ready != ready) $fatal(1, "AXIS_BYPASS_READY");
        p = parity(b.data);
        p[0] ^= b.user[1];
        if (corrupt) begin
          if (!ASYNC || desc || !ready || b.user[1] ||
              (parity(new_o.payload_data) ^ new_o.parity) !== 16'h0010)
            $fatal(1, "AXIS_FAULT expected byte 4 syndrome");
          b.data[37] = !b.data[37];
          faults++;
        end
        if ({new_o.desc,new_o.payload} !== {desc,!desc} ||
            new_o.desc_data !== b.data || new_o.payload_data !== b.data ||
            new_o.parity !== p)
          $fatal(1, "AXIS_ORDER async=%b time=%t beat=%d data=%h parity=%h", ASYNC, $time, beats, b.data, p);
        if (ready) begin
          if (ASYNC) void'(fifo.pop_front());
          if (!desc && b.user[1]) injected++;
          if (!header && b.user[0]) forced_desc++;
          header = b.last;
          if (b.last) packets++;
          beats++;
          popped++;
          taken = 1;
        end else if (desc) desc_stalls++;
        else payload_stalls++;
      end
    end
    consecutive = taken ? consecutive + 1 : 0;
    if (consecutive > longest) longest = consecutive;
    #20ps;
    compare_ports();
  end

  // Changes are away from rising edges. A stalled source retains every field.
  task automatic push(input bit [127:0] d, input bit last,
                      input bit [1:0] user, input bit [15:0] keep);
    @(negedge s_axis_aclk); #100ps;
    s_axis_tvalid = 1;
    s_axis_tdata = d;
    s_axis_tlast = last;
    s_axis_tuser = user;
    s_axis_tkeep = keep;
    do @(posedge s_axis_aclk); while (new_o.ready !== 1'b1);
  endtask

  task automatic idle();
    @(negedge s_axis_aclk); #100ps;
    s_axis_tvalid = 0;
  endtask

  task automatic drain();
    idle();
    while (fifo.size()) @(negedge core_clk);
    repeat (4) @(negedge core_clk);
    #100ps;
    if (!new_o.empty || sent != popped + dropped) $fatal(1, "AXIS_DRAIN async=%b", ASYNC);
  endtask

  task automatic reset_bridge(input bit hard_reset);
    @(negedge s_axis_aclk); #100ps;
    dropped += fifo.size();
    fifo.delete();
    packets = 0;
    beats = 0;
    header = 1;
    core_rst_n = 0;
    if (hard_reset) s_axis_aresetn = 0;
    #100ps;
    compare_ports();
    if (ASYNC && (new_o.ready || new_o.full || !new_o.empty)) $fatal(1, "AXIS_FLUSH");
    repeat (4) @(negedge s_axis_aclk);
    #100ps;
    s_axis_aresetn = 1;
    core_rst_n = 1;
    policy = OPEN;
  endtask

  task automatic reset_in_packet(input bit hard_reset);
    push(128'h1, 0, 0, '1);
    idle();
    while (header) @(negedge core_clk);
    #100ps;
    if (ASYNC) begin
      policy = STOP;
      for (int k = 1; k <= 8; k++) push(k, k == 8, 0, '1);
      idle();
      if (fifo.size() != 8 || !new_o.full) $fatal(1, "AXIS_RESET_NOT_FULL");
    end
    reset_bridge(hard_reset);
  endtask

  task automatic flip_payload();
    policy = HEADERS;
    push(128'h13, 0, 0, '1);
    push(128'hd2, 1, 0, '1);
    idle();
    while (!new_o.payload) @(negedge core_clk);
    @(negedge core_clk); #100ps;
    // Disturb the stored data read path on one accepted payload only.
    // A bridge recomputing parity here would mask the bit flip.
    if (new_o.payload_data !== 128'hd2) $fatal(1, "AXIS_FAULT_SETUP");
    corrupt = 1;
    force dut.core_rx_pack[37] = 1'b1;
    policy = OPEN;
    @(posedge core_clk); #5ps;
    release dut.core_rx_pack[37];
    corrupt = 0;
    if (faults != 1) $fatal(1, "AXIS_FAULT_MISSED");
    $display("AXIS_PARITY_FAULT_PASS bit=37 syndrome=0010 accepted=1");
    drain();
  endtask

  initial begin : stimulus
    bit [127:0] data;
    repeat (5) @(negedge core_clk);
    #100ps;
    checking = 1;
    reset_bridge(1);
    // Continuous bursts, including forced headers and parity injection.
    for (int i = 0; i < 256; i++)
      push({4{32'h83200000 + i}}, (i % 16) == 15, {i[2],(i % 16) == 7}, '1);
    drain();
    reset_in_packet(0);
    if (ASYNC) flip_payload();
    reset_in_packet(1);
    policy = RANDOM_READY;
    for (int i = 0; i < 4096; i++) begin
      rng = advance(rng);
      if (rng[4:0] == 0) idle();
      for (int k = 0; k < 4; k++) begin
        rng = advance(rng);
        data[k*32 +: 32] = rng;
      end
      push(data, rng[2:0] == 0 || i == 4095, {rng[9], &rng[15:13]}, rng[31:16]);
    end
    drain();
    if (popped != 4354 + (ASYNC ? 2 : 0) || !header || !host_stalls ||
        !desc_stalls || !payload_stalls || !injected || !forced_desc ||
        longest < 16 || !partial || dropped != (ASYNC ? 16 : 0) || faults != int'(ASYNC))
      $fatal(1, "AXIS_COVERAGE async=%b sent=%d pop=%d dropped=%d", ASYNC, sent, popped, dropped);
    $display("AXIS_PARITY_CASE_PASS async=%0d host_edges=%0d core_edges=%0d sent=%0d retired=%0d dropped=%0d host_stalls=%0d desc_stalls=%0d payload_stalls=%0d injected=%0d forced_desc=%0d partial_keep=%0d burst=%0d faults=%0d",
             ASYNC,host_edges,core_edges,sent,popped,dropped,host_stalls,desc_stalls,payload_stalls,injected,forced_desc,partial,longest,faults);
    done = 1;
  end
endmodule

module tb_axis_parity_diff;
  wire sync_done, async_done;
  axis_parity_case #(.ASYNC(0)) sync_case(sync_done);
  axis_parity_case #(.ASYNC(1)) async_case(async_done);
  initial begin
    wait (sync_done && async_done);
    $display("AXIS_PARITY_DIFF_PASS configs=2");
    $finish;
  end
  initial #1000000 $fatal(1, "AXIS_TIMEOUT");
endmodule
