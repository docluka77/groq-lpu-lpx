`ifndef GROQ_SWITCH_ELASTIC_SV
`define GROQ_SWITCH_ELASTIC_SV
// Four waiting data frames per source. Only a bypassed frame or the
// oldest buffered entry can win. Full + simultaneous grant admits a
// replacement, and a full blocked FIFO retains its contents on overload.
module groq_switch_elastic #(parameter int W=189) (
    input logic clk, rst_n, valid_i, grant_i,
    input logic [W-1:0] word_i,
    output logic valid_o, overflow_o,
    output logic [W-1:0] word_o
);
    logic [W-1:0] fifo [0:3];
    logic [1:0] head, tail;
    logic [2:0] count;
    wire buffered = count != 0;
    wire pop = buffered && grant_i;
    wire store = valid_i && word_i[W-1 -: 2]==2'b01 && (buffered || !grant_i);
    assign overflow_o = store && count==4 && !pop;
    wire push = store && !overflow_o;
    assign valid_o = buffered || valid_i;
    assign word_o = buffered ? fifo[head] : word_i;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            head <= 0;
            tail <= 0;
            count <= 0;
        end else begin
            if (push) begin
                fifo[tail] <= word_i;
                tail <= tail + 1'b1;
            end
            if (pop) head <= head + 1'b1;
            case ({push,pop})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: ;
            endcase
        end
    end
endmodule

`endif
