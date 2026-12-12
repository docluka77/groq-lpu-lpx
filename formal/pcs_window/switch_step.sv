// Inductive model of a four-element logical queue (no circular addressing
// in the reference update). Prove data/order and ring shape for one step
// starting at ANY legal state, including simultaneous full pop/push.
module switch_step(input logic clk, rst_n, valid, grant,
                   input logic [188:0] frame, output logic bad);
    logic shown, overflow;
    logic [188:0] front;
    groq_switch_elastic dut(.clk(clk),.rst_n(rst_n),.valid_i(valid),.word_i(frame),
        .grant_i(grant),.valid_o(shown),.word_o(front),.overflow_o(overflow));
    logic [188:0] ordered [0:3], expected [0:3];
    logic [3:0] mismatch;
    logic [2:0] next_count;
    logic valid_step, bad_output;
    wire [2:0] size = dut.count;
    wire shape = (size<=4 && dut.tail==2'(dut.head+size));
    wire have_data = valid && frame[188:187]==2'b01;
    wire [2:0] left = (size!=0 && grant) ? size-1'b1 : size;
    wire add = have_data && left<4 && (size!=0 || !grant);
    for (genvar k=0; k<4; k++) begin
        assign ordered[k] = dut.fifo[2'(dut.head+k)];
        assign mismatch[k] = k<size && expected[k]!=ordered[k];
        always_ff @(posedge clk) begin
            if (add && k==left) expected[k] <= frame;
            else if (grant) expected[k] <= ordered[(k+1)%4];
            else expected[k] <= ordered[k];
        end
    end
    always_ff @(posedge clk) begin
        valid_step <= shape;
        next_count <= left + 3'(add);
        bad_output <= (shown != (size!=0 || valid)) ||
                      (overflow != (have_data && left==4)) ||
                      (shown && front != (size==0 ? frame : ordered[0]));
    end
    assign bad = valid_step && (bad_output || !shape || next_count!=size || |mismatch);
endmodule
