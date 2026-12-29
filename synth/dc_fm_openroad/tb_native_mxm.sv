// Six outputs including masks and full accumulators are compared on every edge.
// A slow functional clock keeps this check independent of the 2 ns STA target.
`timescale 1ns/1ps
module tb_native_mxm;
    logic clk, rst_n, act_zero_gate_en_i, accum_clear_i, accum_preload_en_i;
    logic bg_wt_load_en_i, stream_act_valid_i, stream_wt_valid_i;
    logic [3:0] mxm_op_i, prec_mode_i, weight_row_idx_i, bg_wt_row_idx_i;
    logic [127:0] bg_wt_data_i, stream_act_data_i, stream_wt_data_i;
    logic [511:0] accum_preload_data_i;
    logic corrupt;
    wire [127:0] gate_act = stream_act_data_i ^ {127'b0, corrupt};
    wire [662:0] got, expected;
    // active, mask, count, valid, stream data, full accumulator
    groq_mxm_slice golden(
        .active_bank_o(expected[662]), .zero_skip_gate_mask_o(expected[661:646]),
        .zero_skip_count_o(expected[645:641]), .out_valid_o(expected[640]),
        .stream_out_data_o(expected[639:512]), .accum_vec_o(expected[511:0]), .*);
    groq_native_mxm gate_dut(
        .stream_act_data_i(gate_act), .active_bank_o(got[662]),
        .zero_skip_gate_mask_o(got[661:646]), .zero_skip_count_o(got[645:641]),
        .out_valid_o(got[640]), .stream_out_data_o(got[639:512]),
        .accum_vec_o(got[511:0]), .*);

    integer checks, valid, issued;
    logic [31:0] seed;
    function automatic logic [31:0] step(input logic [31:0] x);
        logic [31:0] t;
        t=x^(x<<13);
        t=t^(t>>17);
        return t^(t<<5);
    endfunction
    initial begin
        clk=0; checks=0; valid=0; issued=0; seed=32'h5f0cd8c;
        for (int mode=0; mode<5; mode++) begin
            for (int n=0; n<64; n++) begin
                rst_n=n>=2;
                prec_mode_i=mode[3:0];
                weight_row_idx_i=n[3:0]-4'd2;
                bg_wt_row_idx_i=weight_row_idx_i;
                stream_wt_valid_i=n[0];
                stream_act_valid_i=(n%11!=0);
                bg_wt_load_en_i=(n>=2 && n<34);
                act_zero_gate_en_i=(n%4!=0);
                accum_clear_i=n==49;
                accum_preload_en_i=n==45;
                if (n<2 || n>=62) mxm_op_i=groq_pkg::MXM_NOP;
                else if (n<18) mxm_op_i=groq_pkg::MXM_LOAD_WEIGHT_B0;
                else if (n==34 || n==57) mxm_op_i=groq_pkg::MXM_SWAP_WEIGHT;
                else if (n==35) mxm_op_i=groq_pkg::MXM_ACCUM_PRELOAD;
                else if (n==54) mxm_op_i=groq_pkg::MXM_ACCUM_CLEAR;
                else if (n==55) mxm_op_i=groq_pkg::MXM_LOAD_WEIGHT_B1;
                else mxm_op_i=groq_pkg::MXM_SYSTOLIC_EXEC;
                for (int j=0; j<16; j++) begin
                    seed=step(seed);
                    accum_preload_data_i[j*32+:32]=seed;
                    stream_act_data_i[j*8+:8]=(j+n)%7==0 ? 8'h00 : seed[23:16];
                    stream_wt_data_i[j*8+:8]=seed[15:8];
                    bg_wt_data_i[j*8+:8]=seed[7:0];
                end
                if (n==18) stream_act_data_i='0;
                if (n==19) stream_act_data_i={8{16'h807f}};
                corrupt=$test$plusargs("FLIP_ACT") && mode==0 && n==18;
                if (stream_act_valid_i && mxm_op_i==groq_pkg::MXM_SYSTOLIC_EXEC) issued++;
                #10 clk=1;
                #9;
                if ($isunknown(expected) || got!==expected)
                    $fatal(1,"MXM_MISMATCH mode=%0d n=%0d diff=%h",mode,n,got^expected);
                checks++;
                if (got[640]) valid++;
                #1 clk=0;
            end
        end
        if (issued!=valid || checks!=320 || valid==0) $fatal(1,"bad coverage");
        $display("NATIVE_MXM_PASS checks=%0d valid=%0d bits=%0d",checks,valid,checks*663);
        $finish;
    end
endmodule
