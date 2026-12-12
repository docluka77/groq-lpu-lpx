// Reliable SEND interface for arbitrary payloads. One active send per
// source and destination, eight credits per destination including queued
// completions. Sources hold their entire offer until valid && ready.
// No raw pulse is launched into a busy PCS. Committed words survive
// retrain and soft flush; only a cold reset discards them.
module groq_nim_pcs_fabric (
    input  logic clk, rst_n, link_enable_i, retrain_i, soft_flush_i,
    input  logic ts1_i, ts2_i, lock_i,
    input  logic [7:0] in_valid_i,
    output logic [7:0] in_ready_o,
    input  logic [7:0][2:0] dst_i,
    input  logic [7:0][31:0] tag_i,
    input  logic [7:0][127:0] data_i,
    output logic [7:0] out_valid_o,
    input  logic [7:0] out_ready_i,
    output logic [7:0][2:0] src_o,
    output logic [7:0][31:0] tag_o,
    output logic [7:0][127:0] data_o,
    output logic [7:0][1:0] status_o,
    // Per-receiving-port probes. Injection flips a payload or sequence
    // bit on the next transfer. Tie both inputs low in normal operation.
    input  logic [7:0] flip_data_i, flip_seq_i,
    output logic [7:0] arrival_o, crc_o, retry_o, commit_o, up_o,
    output logic [7:0] pending_o,
    output logic fault_o
);
    localparam logic [1:0] OK=0, RETRY_LIMIT=1, INTERRUPTED=2, PROTOCOL=3;
    logic [15:0] tick;
    logic [7:0] busy, locked, fire, txv, txready, pv, rxv, nack, retry;
    logic [7:0] delivered, nimerr, bad, port_err, exhausted, wrong, invalid;
    logic [7:0][2:0] owner, winner;
    logic [7:0][3:0] age, txdst, rxdst, seq_tx;
    logic [7:0][1:0] txport, retry_idx, attempt, outcome, wire_idx;
    logic [7:0][7:0] grant, txcrc, saved_crc;
    logic [7:0][15:0] txtime, saved_time, txphase, rxphase;
    logic [7:0][31:0] stamp;
    logic [7:0][127:0] txdata, rxdata, payload, txmask, rxmask;
    logic [7:0][161:0] sent, pipeline, received;
    logic [7:0] rx_valid, data_frame;
    logic restart;
    wire cut = !link_enable_i || retrain_i || soft_flush_i || !(&up_o);
    wire running = rst_n && !cut && !restart;
    assign pending_o=busy;
    assign fire=in_valid_i & in_ready_o;
    assign arrival_o=rx_valid & {8{running}};
    assign retry_o=retry & {8{running}};

    // Translate the per-source TX mask to the destination RX mask before
    // the channel. The PCS still computes and checks the frame CRC.
    function automatic logic [127:0] mask(input logic [15:0] seed);
        logic [15:0] x;
        x=seed;
        for(int i=0;i<128;i++) begin
            x={x[14:0],^(x & 16'hb400)};
            mask[i]=x[0];
        end
    endfunction
    function automatic logic [15:0] step(input logic [15:0] seed);
        logic [15:0] x;
        x=seed;
        for(int i=0;i<16;i++) x={x[14:0],^(x & 16'hb400)};
        return x;
    endfunction

    always_comb begin
        locked='0;
        for(int d=0;d<8;d++) if(busy[d]) locked[owner[d]]=1;
    end
    always_comb begin
        in_ready_o='0;
        for(int d=0;d<8;d++) in_ready_o |= grant[d];
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if(!rst_n) begin tick<=0;restart<=1;fault_o<=0;end
        else begin
            tick<=tick+1'b1;
            restart<=cut;
            if(|port_err || |wrong || |invalid || |nimerr) fault_o<=1;
        end
    end
    for(genvar d=0;d<8;d++) begin : dest
        logic [7:0] requests;
        wire [2:0] s=owner[d];
        for(genvar k=0;k<8;k++)
            assign requests[k]=in_valid_i[k] && dst_i[k]==3'(d) && !locked[k] && txready[k];
        always_comb begin
            winner[d]=0;
            for(int k=0;k<8;k++) if(grant[d][k]) winner[d]=3'(k);
        end
        // SEND T, PCS T+1, arrivals T+2,4,6,8. RealSync T+9, NIM
        // registered payload and commit T+10, FIFO visible at T+11.
        assign commit_o[d]=busy[d] && (cut || age[d]==9);
        assign wrong[d]=running && busy[d] &&
            ((data_frame[s] && sent[s][143:140]!=4'(d)) ||
             (rxv[d] && rxdst[d]!=4'(d)));
        assign invalid[d]=running && (delivered[d]!=(busy[d] && age[d]==9 && !exhausted[d] && !bad[d]));
        assign outcome[d]=cut ? INTERRUPTED :
                (bad[d] || invalid[d]) ? PROTOCOL : exhausted[d] ? RETRY_LIMIT : OK;
        groq_retire_port #(.WIDTH(165)) queue(
            .clk(clk),.rst_n(rst_n),.issue_slot_i(running && !busy[d]),
            .request_i(requests),.grant_o(grant[d]),.commit_i(commit_o[d]),
            .word_i({s,stamp[d],outcome[d],outcome[d]==OK ? payload[d] : 128'b0}),
            .valid_o(out_valid_o[d]),.ready_i(out_ready_i[d]),
            .word_o({src_o[d],tag_o[d],status_o[d],data_o[d]}),.fault_o(port_err[d]));
        assign received[d]=pipeline[d] ^ {33'b0,flip_seq_i[d],127'b0,flip_data_i[d]};
        always_ff @(posedge clk or negedge rst_n) begin
            if(!rst_n) begin
                busy[d]<=0;owner[d]<=0;stamp[d]<=0;age[d]<=0;attempt[d]<=0;
                rx_valid[d]<=0;wire_idx[d]<=0;pipeline[d]<=0;saved_crc[d]<=0;
                saved_time[d]<=0;exhausted[d]<=0;bad[d]<=0;
            end else begin
                rx_valid[d]<=0;
                if(commit_o[d]) busy[d]<=0;
                if(|grant[d]) begin
                    busy[d]<=1;owner[d]<=winner[d];stamp[d]<=tag_i[winner[d]];
                    age[d]<=0;attempt[d]<=0;exhausted[d]<=0;bad[d]<=0;
                end else if(busy[d] && !cut) begin
                    age[d]<=age[d]+1'b1;
                    if(wrong[d] || nimerr[d]) bad[d]<=1;
                    if(age[d]==0) begin
                        saved_time[d]<=txtime[s];
                        saved_crc[d]<=txcrc[s];
                    end
                    if(data_frame[s]) begin
                        // Route by the granted source, never by damaged
                        // sequence or destination bits from the wire.
                        rx_valid[d]<=1;
                        pipeline[d]<=sent[s] ^ {34'b0,txmask[s]^rxmask[d]};
                        wire_idx[d]<=seq_tx[s][1:0];
                    end
                    if(nack[d]) begin
                        if(attempt[d]==3) exhausted[d]<=1;
                        else attempt[d]<=attempt[d]+1'b1;
                    end
                end
            end
        end
    end
    for(genvar c=0;c<8;c++) begin : chip
        // Registered feedback to the actual owner. The TX sequence is
        // captured before fault injection. A CRC-failing header is untrusted.
        always_ff @(posedge clk or negedge rst_n) begin
            if(!rst_n) begin retry[c]<=0;retry_idx[c]<=0;end
            else begin
                retry[c]<=0;
                for(int d=0;d<8;d++)
                    if(running && busy[d] && owner[d]==3'(c) && nack[d] && attempt[d]<3) begin
                        retry[c]<=1;retry_idx[c]<=wire_idx[d];
                    end
            end
        end
        assign data_frame[c]=running && pv[c] && sent[c][161:160]==2'b01;
        assign txmask[c]=mask(txphase[c]);
        assign rxmask[c]=mask(rxphase[c]);
        always_ff @(posedge clk or negedge rst_n) begin
            if(!rst_n) begin txphase[c]<=16'hace1;rxphase[c]<=16'hace1;end
            else if(!running) begin txphase[c]<=16'hace1;rxphase[c]<=16'hace1;end
            else begin
                if(data_frame[c]) txphase[c]<=step(txphase[c]);
                if(arrival_o[c]) rxphase[c]<=step(rxphase[c]);
            end
        end
        groq_nim_realsync nim(
            .clk(clk),.rst_n(rst_n && !restart),.op_valid_i(fire[c]),.nim_op_i(groq_pkg::NIM_SEND),
            .realsync_aligned_time_i(tick),.expected_flight_cycles_i(16'd9),
            .local_chip_id_i(4'(c)),.tx_dst_chip_i({1'b0,dst_i[c]}),
            .ugal_nonminimal_en_i(1'b0),.link_congested_i(1'b0),
            .local_stream_in_valid_i(fire[c]),.local_stream_in_data_i(data_i[c]),
            .local_stream_out_valid_o(delivered[c]),.local_stream_out_data_o(payload[c]),
            .c2c_rx_valid_i(rxv[c] && running),.c2c_rx_data_i(rxdata[c]),
            .c2c_rx_tx_timestamp_i(saved_time[c]),.c2c_rx_dst_chip_i(rxdst[c]),
            .c2c_rx_crc8_i(saved_crc[c]),.c2c_tx_valid_o(txv[c]),.c2c_tx_data_o(txdata[c]),
            .c2c_tx_timestamp_o(txtime[c]),.c2c_tx_dst_chip_o(txdst[c]),
            .c2c_tx_crc8_o(txcrc[c]),.c2c_tx_port_sel_o(txport[c]),
            .deskew_release_valid_o(),.deskew_released_target_cycle_o(),
            .realsync_ping_ack_o(),.measured_skew_o(),.crc_err_o(nimerr[c]));
        groq_c2c_serdes_pcs pcs(
            .clk(clk),.rst_n(rst_n),.link_enable_i(link_enable_i && !soft_flush_i),
            .scramble_en_i(1'b1),.rx_ts1_seen_i(ts1_i),.rx_ts2_seen_i(ts2_i),
            .deskew_done_i(lock_i),.retrain_req_i(retrain_i),.local_realsync_cnt_i(tick[7:0]),
            .rx_beacon_ts_i(tick[7:0]),.tx_flit_valid_i(txv[c] && running),.tx_flit_data_i(txdata[c]),
            .tx_dst_chip_i(txdst[c]),.tx_hop_cnt_i({2'b0,txport[c]}),.tx_opcode_i(txcrc[c][3:0]),
            .tx_ready_o(txready[c]),.nack_req_i(retry_o[c]),.nack_seq_i(retry_idx[c]),
            .phy_tx_valid_o(pv[c]),.phy_tx_frame_o(sent[c]),.tx_seq_num_o(seq_tx[c]),
            .phy_rx_valid_i(arrival_o[c]),.phy_rx_frame_i(received[c]),
            .rx_flit_valid_o(rxv[c]),.rx_flit_data_o(rxdata[c]),.rx_dst_chip_o(rxdst[c]),
            .rx_crc16_err_o(crc_o[c]),.nack_req_o(nack[c]),.link_up_o(up_o[c]),
            .tx_sync_hdr_o(),.tx_crc16_o(),.tx_meta_o(),.tx_scrambled_payload_o(),
            .replay_active_o(),.rx_hop_cnt_o(),.rx_opcode_o(),.rx_seq_num_o(),
            .rx_sync_err_o(),.nack_seq_o(),.link_state_o(),.measured_skew_o());
    end
endmodule
