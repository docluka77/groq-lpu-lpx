// Count only handshakes. NACK, retrain and TX valid are independent inputs.
module check(input logic clk, rst_n, send, nack, retrain, input logic [1:0] req,
             output logic bad, hit);
    logic ready, up, active, wire_valid;
    logic [3:0] seq_no, accepted;
    groq_c2c_serdes_pcs dut(
        .clk(clk), .rst_n(rst_n), .link_enable_i(1'b1), .scramble_en_i(1'b0),
        .rx_ts1_seen_i(1'b1), .rx_ts2_seen_i(1'b1), .deskew_done_i(1'b1),
        .retrain_req_i(retrain), .local_realsync_cnt_i('0), .rx_beacon_ts_i('0),
        .tx_flit_valid_i(send), .tx_flit_data_i('0), .tx_dst_chip_i('0),
        .tx_hop_cnt_i('0), .tx_opcode_i('0), .tx_ready_o(ready),
        .nack_req_i(nack), .nack_seq_i(req), .phy_tx_valid_o(wire_valid),
        .tx_seq_num_o(seq_no), .replay_active_o(active), .link_up_o(up),
        .phy_rx_valid_i(1'b0), .phy_rx_frame_i('0));
    logic blocked;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            accepted <= '0;
            blocked <= 0;
        end else begin
            if (ready && send) accepted <= accepted + 1'b1;
            blocked <= up && send && nack && !wire_valid && !ready;
        end
    end
    assign hit = blocked && send && ready && wire_valid;
    assign bad = rst_n && ((ready != (up && !active && !nack)) ||
                            (ready && (wire_valid != send || (send && seq_no != accepted))));
endmodule
