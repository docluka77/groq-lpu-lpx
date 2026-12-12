// Independently reconstruct the winner after the optional delay. Reverse
// feedback belongs exclusively to the winner of this cycle, even if the
// source at this destination has changed since the preceding transfer.
module check_feedback(
  input logic clk, rst_n,
  input logic [7:0] issued, rejected, feedback,
  input logic [7:0][2:0] dest,
  input logic [7:0][161:0] frame,
  input logic [7:0][1:0] rejected_id, feedback_id
);
  logic [7:0] expected;
  logic [7:0][1:0] expected_id;
  logic [7:0] have_previous;
  logic [7:0][2:0] previous;
  integer checked=0, changed=0, conflicts=0, data_waits=0;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      expected <= 0;
      expected_id <= 0;
      have_previous <= 0;
      previous <= 0;
    end else begin
      if (feedback !== expected || feedback_id !== expected_id)
        $fatal(1,"FEEDBACK: expected %h/%h observed %h/%h",expected,expected_id,feedback,feedback_id);
      expected <= 0;
      expected_id <= 0;
      for (int d=0; d<8; d++) begin
        int winner;
        winner=-1;
        for (int s=7; s>=0; s--) begin
          if (issued[s] && dest[s]==d) begin
            if (winner>=0) begin
              conflicts++;
              if (frame[winner][161:160] == 2'b01) data_waits++;
            end
            winner=s;
          end
        end
        if (winner>=0) begin
          previous[d] <= winner;
          have_previous[d] <= 1;
        end
        if (rejected[d]) begin
          if (winner<0) $fatal(1,"NACK without a transfer to %0d",d);
          if (have_previous[d] && previous[d]!=winner) changed++;
          checked++;
          expected[winner] <= 1;
          expected_id[winner] <= rejected_id[d];
        end
      end
    end
  end
  final $display("NACK_MONITOR checks=%0d source_changes=%0d switch_conflicts=%0d data_waits=%0d",checked,changed,conflicts,data_waits);
endmodule

bind groq_dragonfly_8chip_cluster check_feedback u_reverse_check(
    .clk(clk), .rst_n(rst_n), .issued(link_tx_valid_eff), .dest(link_tx_dst_eff),
    .frame(link_tx_frame_eff),
    .rejected(pcs_nack_out), .rejected_id(pcs_nack_seq_out),
    .feedback(pcs_nack_in), .feedback_id(pcs_nack_seq_in));

// The NIM has pulse outputs and no ready input. Count pulses offered when
// an active link is busy independently from simultaneous switch contenders.
module check_offer(input logic clk, rst_n, up, send, ready);
  integer blocked=0;
  always @(posedge clk) if (rst_n && up && send && !ready) blocked++;
  final $display("OFFER_MONITOR %m blocked=%0d",blocked);
endmodule
bind groq_c2c_serdes_pcs check_offer u_offer(
    .clk(clk), .rst_n(rst_n), .up(link_up_o), .send(tx_flit_valid_i), .ready(tx_ready_o));

// Independent, unbounded source queue. Compare all 189 bits, not just
// data, so a changed route, timestamp or CRC during a stall is observable.
module check_delivery(input logic clk, rst_n, valid_i, grant_i, valid_o, overflow_o,
                      input logic [188:0] word_i, word_o);
  logic [188:0] pending[$];
  integer inputs=0, outputs=0, highwater=0;
  always @(posedge clk) begin
    if (!rst_n) begin
      if (pending.size()) $fatal(1,"RESET_WITH_UNDELIVERED_DATA");
      pending.delete();
    end else begin
      if (overflow_o) $fatal(1,"SWITCH_OVERFLOW");
      if (valid_i && word_i[188:187]==2'b01) begin
        pending.push_back(word_i);
        inputs++;
      end
      if (pending.size() && (!valid_o || pending[0] !== word_o))
        $fatal(1,"SWITCH_DATA_ORDER");
      if (valid_o && grant_i && word_o[188:187]==2'b01) begin
        if (!pending.size()) $fatal(1,"SWITCH_DUPLICATE");
        void'(pending.pop_front());
        outputs++;
      end
      if (pending.size()>highwater) highwater=pending.size();
    end
  end
  final begin
    $display("SWITCH_DELIVERY %m inputs=%0d outputs=%0d peak=%0d",inputs,outputs,highwater);
    if (inputs!=outputs) $fatal(1,"SWITCH_DRAIN");
  end
endmodule
bind groq_switch_elastic check_delivery u_delivery(.*);
