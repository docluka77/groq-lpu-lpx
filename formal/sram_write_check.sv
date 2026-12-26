// One transition of the inferred 8 x 72 SRAM. All inputs are shared.
// Do not condition comparisons on read validity, MBIST phase or reachability.
module sram_write_check (
    input wire clk, rst_n, ce_n, we_n, slp_n, ds_n, sd_n, repair_en, mbist_en,
    input wire [8:0] bwe_n,
    input wire [2:0] addr, repair_addr,
    input wire [71:0] wdata,
    output wire [7:0] row_diff,
    output wire [1:0] saved_diff,
    output wire spare_diff, march_diff, state_diff, output_diff, mismatch
);
    wire [71:0] gold_rd, dut_rd;
    wire [1:0] gold_power, dut_power;
    wire gold_valid, gold_ready, gold_done, gold_fail;
    wire dut_valid, dut_ready, dut_done, dut_fail;

    golden_sram_macro_sp #(.ADDR_W(3), .DEPTH(8), .DATA_W(64), .ECC_W(8)) gold (
        .rdata(gold_rd), .rvalid(gold_valid), .pwr_mode(gold_power),
        .sram_ready(gold_ready), .mbist_done(gold_done), .mbist_fail(gold_fail), .*
    );
    groq_sram_macro_sp #(.ADDR_W(3), .DEPTH(8), .DATA_W(64), .ECC_W(8)) dut (
        .rdata(dut_rd), .rvalid(dut_valid), .pwr_mode(dut_power),
        .sram_ready(dut_ready), .mbist_done(dut_done), .mbist_fail(dut_fail), .*
    );

    for (genvar row = 0; row < 8; row++) begin : compare_rows
        assign row_diff[row] = gold.mem[row] != dut.mem[row];
    end
    assign spare_diff = gold.spare_word != dut.spare_word;
    assign saved_diff = {gold.saved_valid_q, gold.saved_bad_q} ^
                        {dut.saved_valid_q, dut.saved_bad_q};
    assign march_diff = {gold.mbist_state, gold.mbist_addr, gold.mbist_sub} !=
                        {dut.mbist_state, dut.mbist_addr, dut.mbist_sub};

    // 576 array + 72 spare + 7 March + 2 saved + 75 registered outputs.
    wire registered_diff = {gold_rd, gold_valid, gold_done, gold_fail} !=
                           {dut_rd, dut_valid, dut_done, dut_fail};
    assign state_diff = (|row_diff) || spare_diff || march_diff ||
                        (|saved_diff) || registered_diff;
    // Keep combinational outputs out of the old-state equality hypothesis.
    assign output_diff = registered_diff ||
                         ({gold_power, gold_ready} != {dut_power, dut_ready});
    assign mismatch = state_diff || output_diff;
endmodule
