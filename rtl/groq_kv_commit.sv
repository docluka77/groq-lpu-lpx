`ifndef GROQ_KV_COMMIT_SV
`define GROQ_KV_COMMIT_SV
`default_nettype none

// One reservation per accepted block until a real SRAM write. Four cycles
// elapse from input handshake to the first SRAM edge. Five reservations
// sustain a transfer per cycle without a combinational grant -> ready path.
module groq_kv_commit #(
  parameter int unsigned P_WIDTH = 140
) (
  input  logic               clk_i,
  input  logic               rst_ni,
  input  logic               accept_i,
  input  logic               return_valid_i,
  input  logic [P_WIDTH-1:0] return_data_i,
  input  logic               grant_i,
  output logic               space_o,
  output logic               pending_o,
  output logic               valid_o,
  output logic [P_WIDTH-1:0] data_o
);
  logic [2:0] fill_q, pending_q;
  logic [P_WIDTH-1:0] fifo_q [0:4];

  wire queued = |fill_q;
  assign space_o = pending_q < 3'd5;
  assign pending_o = |pending_q;
  assign valid_o = queued || return_valid_i;
  assign data_o = queued ? fifo_q[0] : return_data_i;

  wire commit = valid_o && grant_i;
  wire pop = queued && grant_i;
  wire push = return_valid_i && (queued || !grant_i);
  wire [2:0] tail = fill_q - {2'b0, pop};

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      fill_q <= '0;
      pending_q <= '0;
    end else begin
      fill_q <= tail + {2'b0, push};
      if (accept_i && !commit) pending_q <= pending_q + 3'd1;
      if (!accept_i && commit) pending_q <= pending_q - 3'd1;
    end
  end

  // Only the prefix [0, fill_q) is live. Do not reset the data array.
  // A new result replaces the vacated tail during simultaneous pop/push.
  for (genvar i = 0; i < 5; i++) begin : gen_slots
    if (i < 4) begin : gen_shift
      always_ff @(posedge clk_i) begin
        if (push && tail == 3'(i)) fifo_q[i] <= return_data_i;
        else if (pop) fifo_q[i] <= fifo_q[i+1];
      end
    end else begin : gen_last
      always_ff @(posedge clk_i) begin
        if (push && tail == 3'(i)) fifo_q[i] <= return_data_i;
      end
    end
  end
endmodule
`endif
