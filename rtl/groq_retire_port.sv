// Destination reservation and retirement. A credit is occupied from
// source admission through the final output handshake, including flight.
module groq_retire_port #(parameter int WIDTH=163, LG_DEPTH=3) (
    input logic clk, rst_n, issue_slot_i,
    input logic [7:0] request_i,
    output logic [7:0] grant_o,
    input logic commit_i,
    input logic [WIDTH-1:0] word_i,
    output logic valid_o,
    input logic ready_i,
    output logic [WIDTH-1:0] word_o,
    output logic fault_o
);
    localparam int DEPTH=1<<LG_DEPTH;
    logic [2:0] first;
    logic [LG_DEPTH-1:0] head, tail;
    logic [LG_DEPTH:0] reserved, buffered;
    logic [WIDTH-1:0] fifo [0:DEPTH-1];
    wire pop = valid_o && ready_i;
    wire issue = |grant_o;
    wire commit = commit_i && buffered < reserved;
    assign fault_o = commit_i && !commit;
    assign valid_o = buffered != 0;
    assign word_o = fifo[head];
    always_comb begin
        grant_o = '0;
        if (rst_n && issue_slot_i && (reserved < (LG_DEPTH+1)'(DEPTH) || pop))
            for (int offset=0; offset<8; offset++)
                if (!(|grant_o) && request_i[3'(first+offset)])
                    grant_o[3'(first+offset)] = 1'b1;
    end
    // Empty slots are not observable. Only reset pointers and counters.
    always_ff @(posedge clk)
        if (commit) fifo[tail] <= word_i;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            first <= 0;
            head <= 0;
            tail <= 0;
            reserved <= 0;
            buffered <= 0;
        end else begin
            for (int s=0; s<8; s++)
                if (grant_o[s]) first <= 3'(s+1);
            if (pop) head <= head + 1'b1;
            if (commit) begin
                tail <= tail + 1'b1;
            end
            reserved <= reserved + (LG_DEPTH+1)'(issue) - (LG_DEPTH+1)'(pop);
            buffered <= buffered + (LG_DEPTH+1)'(commit) - (LG_DEPTH+1)'(pop);
        end
    end
endmodule
