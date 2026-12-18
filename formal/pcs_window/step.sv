// Arbitrary link and replay state, payload, metadata and wire input.
// Check every accepted TX sequence/bank write and the RX scramble phase.
module step(input logic clk, rst_n, enable, retrain, scramble, send, nack, receive,
            input logic [161:0] raw, input logic [127:0] data,
            input logic [11:0] header, input logic [1:0] req, watch_slot,
            output logic bad);
    logic up, ready, active;
    groq_c2c_serdes_pcs dut(
        .clk(clk), .rst_n(rst_n), .link_enable_i(enable), .scramble_en_i(scramble),
        .rx_ts1_seen_i(1'b1), .rx_ts2_seen_i(1'b1), .deskew_done_i(1'b1),
        .retrain_req_i(retrain), .local_realsync_cnt_i('0), .rx_beacon_ts_i('0),
        .tx_flit_valid_i(send), .tx_flit_data_i(data), .tx_dst_chip_i(header[11:8]),
        .tx_hop_cnt_i(header[7:4]), .tx_opcode_i(header[3:0]), .tx_ready_o(ready),
        .nack_req_i(nack), .nack_seq_i(req), .replay_active_o(active), .link_up_o(up),
        .phy_rx_valid_i(receive), .phy_rx_frame_i(raw));
    logic [3:0] next_seq;
    logic [15:0] next_mask;
    logic [1:0] saved_slot;
    logic [144:0] next_entry;
    function automatic logic [144:0] entry(input logic [1:0] i);
        return {dut.replay_valid_q[i],dut.replay_seq_hi_q[i],i,dut.replay_hdr_q[i],dut.replay_data_q[i]};
    endfunction
    function automatic logic [15:0] advance(input logic [15:0] x);
        for (int i=0; i<16; i++) x = (x << 1) | 16'(^ (x & 16'hb400));
        return x;
    endfunction
    wire accepted = up && !active && !nack && send;
    always_ff @(posedge clk) begin
        saved_slot <= watch_slot;
        next_seq <= dut.tx_seq_q + 4'(accepted);
        next_entry <= (accepted && dut.tx_seq_q[1:0]==watch_slot) ?
                      {1'b1,dut.tx_seq_q,header,data} : entry(watch_slot);
        if (!up) begin
            next_entry[144] <= 1'b0;
            next_mask <= 16'hace1;
        end
        else if (receive && scramble && raw[161:160]==2'b01)
            next_mask <= advance(dut.rx_lfsr_q);
        else next_mask <= dut.rx_lfsr_q;
    end
    assign bad = (ready != (up && !active && !nack)) ||
                 (next_seq != dut.tx_seq_q) || (next_mask != dut.rx_lfsr_q) ||
                 (entry(saved_slot) != next_entry);
endmodule
