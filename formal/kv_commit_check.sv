// Independent two-state reference for a five-credit, four-cycle return path.
// The requester and SRAM grant are unconstrained. There is no fairness
// assumption: a blocked output must stay intact even if grant never returns.
module kv_commit_check #(
  parameter int unsigned P_WIDTH = 140
) (
  input  wire clk_i, rst_ni, offer_i, grant_i,
  input  wire [P_WIDTH-1:0] payload_i,
  output wire [2:0] level,
  output wire [3:0] reserved,
  output wire accept, returning, space, pending, valid, commit,
  output wire [P_WIDTH-1:0] data,
  output wire bad_state, bad_ports,
  output wire bypass, full_wait, replace_head, mixed_busy, idle
);
  // The four outstanding ages and the number of unconsumed responses are
  // sufficient to derive space. No DUT signal controls the reference.
  logic [3:0] ages_q;
  logic [2:0] backlog_q;
  assign level = backlog_q;
  assign reserved = {1'b0,backlog_q} + {3'b0,ages_q[0]} + {3'b0,ages_q[1]}
                  + {3'b0,ages_q[2]} + {3'b0,ages_q[3]};
  assign accept = rst_ni && offer_i && reserved < 5;
  assign returning = rst_ni && ages_q[3];

  groq_kv_commit #(.P_WIDTH(P_WIDTH)) dut (
    .clk_i(clk_i), .rst_ni(rst_ni), .accept_i(accept),
    .return_valid_i(returning), .return_data_i(payload_i), .grant_i(grant_i),
    .space_o(space), .pending_o(pending), .valid_o(valid), .data_o(data)
  );
  assign commit = valid && grant_i;

  // Record the last five responses, newest first, even when forwarded on
  // arrival. Never shift on a dequeue. The oldest pending response is the
  // one at age backlog-1 in this arrival history. Unused words are arbitrary.
  logic [P_WIDTH-1:0] recent_q [0:4];
  always_ff @(posedge clk_i) begin
    if (returning) begin
      recent_q[0] <= payload_i;
      for (int j = 1; j < 5; j++) recent_q[j] <= recent_q[j-1];
    end
  end

  wire expected_valid = rst_ni && (backlog_q != 0 || returning);
  wire expected_take = expected_valid && grant_i;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      ages_q <= 0;
      backlog_q <= 0;
    end else begin
      ages_q <= {ages_q[2:0], accept};
      backlog_q <= backlog_q + 3'(returning) - 3'(expected_take);
    end
  end

  logic [P_WIDTH-1:0] expected_data;
  always_comb begin
    expected_data = payload_i;
    for (int n = 1; n <= 5; n++)
      if (backlog_q == 3'(n)) expected_data = recent_q[n-1];
  end

  // Port-level properties apply at every step including stalling cycles.
  // On reset no credit is in use and no write is valid. Space during reset
  // and data on an invalid output are deliberately outside the contract.
  assign bad_ports = (pending != (reserved != 0)) ||
                     (rst_ni && (space != (reserved < 5))) ||
                     (valid != expected_valid) || (commit != expected_take) ||
                     (expected_valid && data != expected_data);

  // Auxiliary relation for induction only. FIFO index 0 is oldest, so the
  // live entries must be the reversal of a prefix of the arrival history.
  // The bounded port check and cover queries never assume this relation.
  wire [4:0] wrong_order;
  for (genvar n = 1; n <= 5; n++) begin : gen_length
    wire [n-1:0] mismatch;
    for (genvar j = 0; j < n; j++) begin : gen_word
      assign mismatch[j] = dut.fifo_q[j] != recent_q[n-1-j];
    end
    assign wrong_order[n-1] = backlog_q == 3'(n) && (|mismatch);
  end
  assign bad_state = (reserved > 5) || (dut.fill_q != backlog_q) ||
                     ({1'b0,dut.pending_q} != reserved) || (|wrong_order);

  // Existence checks use observable results too. They cannot pass by
  // filling the reference while the DUT is silent.
  assign bypass = rst_ni && level == 0 && returning && accept &&
                  commit && data == payload_i;
  assign full_wait = rst_ni && level == 5 && offer_i && !space &&
                     pending && valid && !grant_i;
  assign replace_head = rst_ni && level != 0 && returning && accept &&
                        commit && data != payload_i;
  assign mixed_busy = rst_ni && level != 0 && (|ages_q) && pending && valid;
  assign idle = rst_ni && reserved == 0 && space && !pending && !valid;
endmodule
