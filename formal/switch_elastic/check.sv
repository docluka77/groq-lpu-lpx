// Unbounded k-induction (all cycles t -> infinity) + BMC + cover proof of groq_switch_elastic FIFO integrity:
// 1. Exact FIFO order preservation across arbitrary push/grant/bypass patterns
// 2. Simultaneous push + grant when full (count==4) never drops or overflows
// 3. Overload (push when count==4 & !grant) asserts overflow_o and preserves all 4 buffered words
// 4. Control frames (sync != 2'b01) never occupy data FIFO slots
module switch_elastic_check (
    input logic       clk,
    input logic       rst_n,
    input logic       valid_i,
    input logic       grant_i,
    input logic [3:0] word_i
);
    wire       valid_o, overflow_o;
    wire [3:0] word_o;

    groq_switch_elastic #(.W(4)) dut (
        .clk        (clk),
        .rst_n      (rst_n),
        .valid_i    (valid_i),
        .grant_i    (grant_i),
        .word_i     (word_i),
        .valid_o    (valid_o),
        .overflow_o (overflow_o),
        .word_o     (word_o)
    );

    logic [3:0] q [0:3];
    logic [2:0] cnt;
    logic       past_valid = 1'b0;
    always @(posedge clk) past_valid <= 1'b1;

    wire is_data    = valid_i && (word_i[3:2] == 2'b01);
    wire will_pop   = (cnt != 0) && grant_i;
    wire will_store = is_data && ((cnt != 0) || !grant_i);
    wire will_ovf   = will_store && (cnt == 3'd4) && !will_pop;
    wire will_push  = will_store && !will_ovf;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cnt <= 3'd0;
            for (int i = 0; i < 4; i++) q[i] <= 4'd0;
        end else begin
            if (will_pop && will_push) begin
                for (int i = 0; i < 3; i++) q[i] <= q[i + 1];
                q[cnt - 3'd1] <= word_i;
            end else if (will_pop) begin
                for (int i = 0; i < 3; i++) q[i] <= q[i + 1];
                cnt <= cnt - 3'd1;
            end else if (will_push) begin
                q[cnt[1:0]] <= word_i;
                cnt <= cnt + 3'd1;
            end
        end
    end

    always_comb begin
        if (!past_valid) assume (!rst_n);
        else assume (rst_n);
    end

    // Complete inductive state invariant (base case + inductive step hold for ALL t >= 0!)
    always_comb begin
        if (rst_n && past_valid) begin
            assert (cnt <= 3'd4);
            assert (dut.count == cnt);
            assert (dut.tail == (dut.head + cnt[1:0]));
            if (cnt >= 3'd1) assert (dut.fifo[dut.head] == q[0]);
            if (cnt >= 3'd2) assert (dut.fifo[dut.head + 2'd1] == q[1]);
            if (cnt >= 3'd3) assert (dut.fifo[dut.head + 2'd2] == q[2]);
            if (cnt >= 3'd4) assert (dut.fifo[dut.head + 2'd3] == q[3]);
            assert (overflow_o == will_ovf);
            assert (valid_o == ((cnt != 0) || valid_i));
            if (cnt != 0) begin
                assert (word_o == q[0]);
            end else if (valid_i) begin
                assert (word_o == word_i);
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst_n && past_valid) begin
            cover (cnt == 3'd4 && will_pop && will_push && !overflow_o);
            cover (overflow_o);
            cover (cnt == 3'd0 && is_data && grant_i);
        end
    end
endmodule
