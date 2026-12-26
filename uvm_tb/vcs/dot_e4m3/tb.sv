// Port-level test. Python independently decodes both scales and checks this trace.
module tb_dot_e4m3;
  logic clk = 0, rst_n = 0, valid_i, zero_skip_en_i;
  logic accum_en_i = 0, accum_clear_i = 0;
  logic [2:0] mode_i = 5;
  logic [7:0] act_scale_e8m0_i, wt_scale_e8m0_i;
  logic [127:0] act_stream_i, wt_stream_i;
  logic valid_o, nan_inf_flag_o, block_zero_skipped_o;
  logic [5:0] zero_skip_lanes_o;
  logic signed [31:0] unaccum_dot_o, dot_accum_o;
  logic [31:0] dot_fp32_o;
  groq_mxfp8_nvfp4_dot_engine #(.P_LANES(16)) dut (.*);

  localparam int N = 4 * 65536;
  integer fd;
  initial begin
    fd = $fopen("ports.tsv", "w");
    if (!fd) $fatal(1, "cannot write port trace");
    valid_i = 0;
    #1; clk = 1; #1; clk = 0; #1; rst_n = 1;
    for (int k = 0; k <= N; k++) begin
      valid_i = k < N;
      act_scale_e8m0_i = k[15:8];
      wt_scale_e8m0_i = k[7:0];
      zero_skip_en_i = k[17] == k[16];
      // First two sections have no S1 rounding. Last two stress +/- fractions.
      act_stream_i = k[17] ? (k[16] ? 128'h9 : 128'h1)
                           : (k[16] ? {32{4'hf}} : {32{4'h7}});
      wt_stream_i = k[17] ? 128'h1 : {32{4'h7}};
      #1; clk = 1; #1;
      if (valid_o !== (k != 0)) $fatal(1, "valid phase %0d", k);
      if (k != 0)
        $fdisplay(fd, "%0d\t%0d\t%0d\t%08h\t%0d\t%0d\t%0d",
                  k - 1, unaccum_dot_o, dot_accum_o, dot_fp32_o,
                  nan_inf_flag_o, block_zero_skipped_o, zero_skip_lanes_o);
      clk = 0;
    end
    $fclose(fd);
    $display("DOT_E4M3_CAPTURE %0d", N);
    $finish;
  end
endmodule
