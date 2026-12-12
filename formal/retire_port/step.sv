// Check one transition starting in any legal state, including the two
// full cases: all credits outstanding, or all responses already buffered.
// W is the full {source,tag,readback} width. The watched physical slot
// is arbitrary, which checks every data bit through all pointer wraps.
module step(input logic clk,rst_n,slot,commit,take, input logic [7:0] request,
            input logic [162:0] word, input logic [2:0] watched,
            output logic bad, hit, reset_dirty);
    wire [7:0] grant;
    wire valid, fault;
    wire [162:0] response;
    groq_retire_port dut(.clk(clk),.rst_n(rst_n),.issue_slot_i(slot),
        .request_i(request),.grant_o(grant),.commit_i(commit),.word_i(word),
        .valid_o(valid),.ready_i(take),.word_o(response),.fault_o(fault));
    wire [3:0] reserved=dut.reserved, used=dut.buffered;
    wire [2:0] head=dut.head, tail=dut.tail, first=dut.first;
    assign reset_dirty=|{first,head,tail,reserved,used,valid};
    wire legal=reserved<=8 && used<=reserved && tail==3'(head+used);
    wire pop=used!=0 && take;
    wire push=commit && reserved>used;
    wire opportunity=slot && (reserved<8 || pop);
    wire [2:0] owner = ({3{grant[1]}} & 3'd1) | ({3{grant[2]}} & 3'd2) |
        ({3{grant[3]}} & 3'd3) | ({3{grant[4]}} & 3'd4) | ({3{grant[5]}} & 3'd5) |
        ({3{grant[6]}} & 3'd6) | ({3{grant[7]}} & 3'd7);
    wire [2:0] distance=watched-first;
    wire [2:0] selected=owner-first;
    wire [7:0] multiple=grant & (grant-1'b1);
    logic check_step, old_bad, keep, waiting;
    logic [2:0] h,t,p,address,rank;
    logic [3:0] count,credits;
    logic [162:0] saved,expected;
    always_ff @(posedge clk) begin
        check_step <= legal;
        old_bad <= (valid != (used!=0)) || (fault != (commit && !push)) ||
              (valid && response!=dut.fifo[head]) || |multiple || |(grant & ~request) ||
              ((|grant)!=(opportunity && |request)) ||
              (opportunity && request[watched] && selected>distance);
        keep <= valid && !take;
        saved <= response;
        address <= watched;
        expected <= push && watched==tail ? word : dut.fifo[watched];
        h <= head + 3'(pop);
        t <= tail + 3'(push);
        p <= |grant ? owner+1'b1 : first;
        count <= used + 4'(push) - 4'(pop);
        credits <= reserved + 4'(|grant) - 4'(pop);
        waiting <= opportunity && request[watched] && !grant[watched];
        rank <= distance;
    end
    wire [2:0] new_rank=address-first;
    assign bad = check_step && (old_bad || !legal || used!=count || reserved!=credits ||
        first!=p || head!=h || tail!=t || dut.fifo[address]!=expected ||
        (keep && (!valid || response!=saved)) || (waiting && new_rank>=rank));
    assign hit = legal && reserved==8 && used==7 && pop && push && |grant;
endmodule
