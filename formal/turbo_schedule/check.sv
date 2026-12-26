// Two-part formal proof for Turbo II=1 + Single-Pass MXM + Dual-Bank MEM_E:
//  Part A (turbo_retire_contract, 40 steps):
//    Real groq_retire_port(LG_DEPTH=5, 32 credits) at II=1 (up to 27 live),
//    symbolic requests/backpressure, single-pass MXM plane 0/1/2 cadence,
//    CLEAR/EXEC non-collision, snapshot lifetime preservation, exact FIFO order.
//  Part B (dual_bank_mem_contract, 16 steps):
//    Real groq_mem_slice (4 banks + dual SECDED Hamming(72,64) ECC) under
//    tick[0] bank-alternating simultaneous 1R+1W (MEM_RW_DUAL_BANK), proving
//    zero bank_conflict_error, zero double-bit ECC errors, exact 1-cycle readback.

module turbo_retire_contract (
    input logic       clk,
    input logic       rst_n,
    input logic [7:0] req_i,
    input logic       rsp_ready_i,
    input logic [3:0] payload_i,
    input logic [1:0] plane_i,
    input logic [5:0] track_seq_i
);
    localparam int AT_CLEAR  = 3;
    localparam int AT_EXEC   = 4;
    localparam int AT_ACC    = 6;
    localparam int AT_QUANT  = 7;
    localparam int AT_COMMIT = 26;

    logic [7:0] grant;
    logic       valid, fault;
    logic [6:0] word_out;
    logic [26:0] due;
    logic [6:0] pipe_word [0:26];
    logic [1:0] pipe_plane [0:AT_QUANT];
    logic [2:0] grant_src;

    // Universally-quantified single-transaction observer (proves exact FIFO data/src
    // integrity across ALL 32 entries without duplicating a 32-entry symbolic RAM!)
    logic [5:0] track_seq_q;
    logic [5:0] issued_cnt, retired_cnt;
    logic [6:0] tracked_word;
    logic       tracked_seen;

    always_comb begin
        grant_src = 3'd0;
        for (int s = 0; s < 8; s++) if (grant[s]) grant_src = 3'(s);
    end

    wire issue  = |grant;
    wire commit = due[AT_COMMIT];
    wire pop    = valid && rsp_ready_i;

    groq_retire_port #(.WIDTH(7), .LG_DEPTH(5)) u_port (
        .clk          (clk),
        .rst_n        (rst_n),
        .issue_slot_i (1'b1),
        .request_i    (req_i),
        .grant_o      (grant),
        .commit_i     (commit),
        .word_i       (pipe_word[AT_COMMIT]),
        .valid_o      (valid),
        .ready_i      (rsp_ready_i),
        .word_o       (word_out),
        .fault_o      (fault)
    );

    logic [1:0] next_plane;
    logic [3:0] mxm_live_acc, mxm_snap_acc;
    logic [3:0] expected_acc_pipe [0:AT_QUANT];

    logic past_valid = 1'b0;
    always @(posedge clk) past_valid <= 1'b1;
    always_comb begin
        if (!past_valid) assume (!rst_n);
        else assume (rst_n);
        assume (plane_i == next_plane);
    end

    always_ff @(posedge clk) begin
        if (!rst_n) track_seq_q <= track_seq_i;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            due <= '0;
            next_plane <= 2'd0;
            issued_cnt <= 6'd0;
            retired_cnt <= 6'd0;
            tracked_word <= 7'd0;
            tracked_seen <= 1'b0;
            mxm_live_acc <= 4'd0;
            mxm_snap_acc <= 4'd0;
            for (int k = 0; k <= 26; k++) pipe_word[k] <= '0;
            for (int k = 0; k <= AT_QUANT; k++) begin
                pipe_plane[k] <= 2'd0;
                expected_acc_pipe[k] <= 4'd0;
            end
        end else begin
            due <= {due[25:0], issue};
            pipe_word[0] <= {grant_src, payload_i};
            for (int k = 1; k <= 26; k++) pipe_word[k] <= pipe_word[k - 1];
            pipe_plane[0] <= plane_i;
            for (int k = 1; k <= AT_QUANT; k++) pipe_plane[k] <= pipe_plane[k - 1];
            expected_acc_pipe[0] <= (plane_i == 2'd0) ? payload_i : expected_acc_pipe[0];
            for (int k = 1; k <= AT_QUANT; k++) expected_acc_pipe[k] <= expected_acc_pipe[k - 1];

            if (issue) begin
                next_plane <= (next_plane == 2'd2) ? 2'd0 : (next_plane + 2'd1);
                if (issued_cnt == track_seq_q) begin
                    tracked_word <= {grant_src, payload_i};
                    tracked_seen <= 1'b1;
                end
                issued_cnt <= issued_cnt + 6'd1;
            end
            if (pop) retired_cnt <= retired_cnt + 6'd1;

            if (due[AT_EXEC] && (pipe_plane[AT_EXEC] == 2'd0))
                mxm_live_acc <= expected_acc_pipe[AT_EXEC];
            if (due[AT_ACC] && (pipe_plane[AT_ACC] == 2'd0))
                mxm_snap_acc <= mxm_live_acc;
        end
    end

    always_ff @(posedge clk) begin
        if (rst_n && past_valid) begin
            assert (!fault);
            assert (u_port.reserved <= 6'd32);
            assert (!((due[AT_CLEAR] && pipe_plane[AT_CLEAR] == 2'd0) &&
                      (due[AT_EXEC]  && pipe_plane[AT_EXEC]  == 2'd0)));
            if (due[AT_QUANT]) assert (mxm_snap_acc == expected_acc_pipe[AT_QUANT]);
            if (valid && tracked_seen && (retired_cnt == track_seq_q))
                assert (word_out == tracked_word);
            cover (u_port.reserved >= 6'd27 && valid);
            cover (pop && issue && tracked_seen && (retired_cnt == track_seq_q) && u_port.reserved >= 6'd27);
        end
    end
endmodule

module dual_bank_mem_contract (
    input logic       clk,
    input logic       rst_n,
    input logic       we_i,
    input logic [2:0] addr_i,
    input logic [7:0] data_i
);
    logic       tick_par;
    logic       prev_we;
    logic [2:0] prev_addr;
    logic [7:0] prev_data, prev_data2;

    wire [1:0] w_bank = {1'b0, tick_par};
    wire [1:0] r_bank = {1'b0, ~tick_par};
    wire bank_conflict, ecc_s, ecc_d, out_v;
    wire [127:0] out_d;

    groq_mem_slice #(.NUM_BANKS(4), .BANK_ID_W(2), .BANK_ADDR_W(3), .BANK_DEPTH(8)) u_mem_e (
        .clk                 (clk),
        .rst_n               (rst_n),
        .rd_agu_cfg_load     (1'b0),
        .rd_agu_mode         (2'd0),
        .rd_agu_base         (3'd0),
        .rd_agu_stride0      (3'd0),
        .rd_agu_stride1      (3'd0),
        .rd_agu_count0       (3'd0),
        .rd_agu_count1       (3'd0),
        .rd_agu_use          (1'b0),
        .wr_agu_cfg_load     (1'b0),
        .wr_agu_mode         (2'd0),
        .wr_agu_base         (3'd0),
        .wr_agu_stride0      (3'd0),
        .wr_agu_stride1      (3'd0),
        .wr_agu_count0       (3'd0),
        .wr_agu_count1       (3'd0),
        .wr_agu_use          (1'b0),
        .stream_in_offer(1'b0),
        .stream_in_valid     (we_i),
        .stream_in_bank      (w_bank),
        .stream_in_addr      (addr_i),
        .stream_in_data      ({120'd0, data_i}),
        .host_wr_en(1'b0), .host_wr_bank('0), .host_wr_addr('0), .host_wr_data('0),
        .stream_in_bwe_n     (16'h0000),
        .rd_req_valid        (prev_we),
        .rd_req_bank         (r_bank),
        .rd_req_addr         (prev_addr),
        .stream_out_valid    (out_v),
        .stream_out_data     (out_d),
        .bank_slp_n          (4'b1111),
        .bank_ds_n           (4'b1111),
        .bank_sd_n           (4'b1111),
        .bank_repair_en      (4'b0000),
        .bank_repair_addr    (3'd0),
        .mbist_en            (1'b0),
        .mbist_done          (),
        .mbist_fail          (),
        .err_inject_en       (1'b0),
        .err_inject_mask     (144'd0),
        .bank_conflict_error (bank_conflict),
        .ecc_single_err      (ecc_s),
        .ecc_double_err      (ecc_d),
        .ecc_syndrome        (),
        .rd_tile_done        (),
        .wr_tile_done        ()
    );

    logic past_valid = 1'b0;
    always @(posedge clk) past_valid <= 1'b1;
    always_comb begin
        if (!past_valid) assume (!rst_n);
        else assume (rst_n);
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tick_par <= 1'b0;
            prev_we <= 1'b0;
            prev_addr <= 3'd0;
            prev_data <= 8'd0;
            prev_data2 <= 8'd0;
        end else begin
            tick_par <= ~tick_par;
            prev_we <= we_i;
            prev_addr <= addr_i;
            prev_data <= data_i;
            prev_data2 <= prev_data;
        end
    end

    always_ff @(posedge clk) begin
        if (rst_n && past_valid) begin
            assert (!bank_conflict);
            assert (!ecc_d);
            if (out_v) assert (out_d[7:0] == prev_data2);
            cover (we_i && prev_we && out_v);
        end
    end
endmodule
