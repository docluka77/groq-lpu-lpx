// Eight arbitrary instruction words per cycle. No instruction, enable,
// notification or reset assumptions are embedded in this harness.
module icu_pc_row_check (
    input  wire                 clk, rst_n, icu_enable_i,
    input  wire [7:0][143:0]    imem_vliw_bundle_i,
    input  wire [7:0]           slice_notify_ready_i,
    input  wire                 realsync_ext_adj_en_i,
    input  wire signed [15:0]   realsync_ext_adj_val_i,
    output wire [7:0][15:0]     pc,
    output wire [7:0][7:0]      rows,
    output wire                 bad_reset, bad_row,
    output wire                 all_rows, outside, wrapped,
    output wire                 entering, releasing, advanced
);
  wire [7:0] waiting;
  wire release_pulse;

  groq_icu_slice #(.P_NUM_SLICES(8), .P_PC_WIDTH(16), .P_PC_ROW(1'b1)) dut (
      .clk(clk), .rst_n(rst_n), .icu_enable_i(icu_enable_i),
      .imem_vliw_bundle_i(imem_vliw_bundle_i),
      .slice_notify_ready_i(slice_notify_ready_i),
      .realsync_ext_adj_en_i(realsync_ext_adj_en_i),
      .realsync_ext_adj_val_i(realsync_ext_adj_val_i),
      .pc_slice_o(pc), .pc_row_o(rows),
      .barrier_waiting_o(waiting), .barrier_release_pulse_o(release_pulse),
      .imem_fetch_en_o(), .slice_vliw_valid_o(), .slice_vliw_bundle_o(),
      .slice_nop_timer_o(), .slice_halted_o(), .barrier_ready_mask_o(),
      .barrier_release_cnt_o(), .realsync_cycle_cnt_o(),
      .realsync_deskew_offset_o(), .realsync_aligned_time_o(),
      .realsync_drift_fault_o()
  );

  // Decode the visible full PC independently. High address bits cannot alias
  // a physical row. The invariant applies during reset, stalls and HALT too.
  wire [7:0][7:0] expected;
  for (genvar s = 0; s < 8; s++) begin : gen_slice
    for (genvar a = 0; a < 8; a++) begin : gen_row
      assign expected[s][a] = (pc[s] == 16'(a));
    end
  end
  assign bad_reset = (pc != '0) || (rows != {8{8'h01}});
  assign bad_row = (rows != expected);

  // Witnesses only. None of these conditions constrain the inductive proof.
  assign all_rows = (pc == {16'd7,16'd6,16'd5,16'd4,16'd3,16'd2,16'd1,16'd0})
                    && !bad_row;
  assign outside = (pc == {16'd14,16'd13,16'd12,16'd11,16'd10,16'd9,16'd8,16'hffff})
                   && (rows == '0) && icu_enable_i
                   && (imem_vliw_bundle_i[0][139:136] == groq_pkg::ICU_NOP);
  assign wrapped = (pc[0] == 16'd0) && (rows[0] == 8'h01);
  assign entering = icu_enable_i && !release_pulse && (slice_notify_ready_i == '0)
                    && (imem_vliw_bundle_i[0][139:136] == groq_pkg::ICU_SYNC_BARRIER)
                    && (imem_vliw_bundle_i[0][95:88] == 8'h02);
  assign releasing = !icu_enable_i && waiting[0] && release_pulse
                     && (slice_notify_ready_i == 8'h02)
                     && (pc[0] == 16'd0) && (rows[0] == 8'h01);
  assign advanced = !waiting[0] && (pc[0] == 16'd1) && (rows[0] == 8'h02);
endmodule
