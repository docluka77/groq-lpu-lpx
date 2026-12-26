// Local abstraction of the external 1RW model at the eight-row proof depth.
// Data is specified on reads only. Prove the address bound at every port.
module fakeram7_2048x39 (
    output logic [38:0] rd_out, input wire [10:0] addr_in, input wire we_in,
    input wire [38:0] wd_in, input wire clk, ce_in
);
    logic [38:0] mem [0:7];
    always_ff @(posedge clk) begin
        if (ce_in && we_in) mem[addr_in[2:0]] <= wd_in;
        if (ce_in && !we_in) rd_out <= mem[addr_in[2:0]];
        else rd_out <= 'x;
    end
endmodule

module sram_mask_check #(parameter bit COMPACT = 0) (
    input wire clk, rst_n, ce_n, we_n, slp_n, ds_n, sd_n, repair_en, mbist_en,
    input wire [8:0] strobe, input wire [2:0] addr, repair_addr,
    input wire [71:0] wdata, output wire array_diff, mismatch, address_error
);
    // Every compact write presented to this proof is all enabled or inert.
    wire [8:0] bwe_n = COMPACT ? {9{strobe[0]}} : strobe;
    wire [71:0] ref_data, data;
    wire [1:0] ref_power, power;
    wire ref_valid, ref_ready, ref_done, ref_fail, valid, ready, done, fail;
    inferred_sram #(.ADDR_W(3), .DEPTH(8)) gold (
        .rdata(ref_data), .rvalid(ref_valid), .sram_ready(ref_ready),
        .pwr_mode(ref_power), .mbist_done(ref_done), .mbist_fail(ref_fail), .*);
    groq_sram_macro_sp #(.ADDR_W(3), .DEPTH(8), .ASAP7_FULL_WORD_ONLY(COMPACT)) dut (
        .rdata(data), .rvalid(valid), .sram_ready(ready),
        .pwr_mode(power), .mbist_done(done), .mbist_fail(fail), .*);

    wire [71:0] assembled [0:7];
    wire [7:0] diff;
    if (COMPACT) begin : pair
        assign address_error =
            (dut.gen_asap7_word.u_asap7_ram_lo.addr_in != 11'(dut.eff_addr)) ||
            (dut.gen_asap7_word.u_asap7_ram_hi.addr_in != 11'(dut.eff_addr));
        for (genvar r = 0; r < 8; r++) begin : words
            assign assembled[r] = {dut.gen_asap7_word.u_asap7_ram_hi.mem[r][32:0],
                                   dut.gen_asap7_word.u_asap7_ram_lo.mem[r]};
        end
    end else begin : masked
        wire [8:0] wrong;
        for (genvar b = 0; b < 9; b++) begin : bytes
            assign wrong[b] = dut.gen_asap7_mask.gen_byte[b].u_byte.addr_in != 11'(dut.eff_addr);
            for (genvar r = 0; r < 8; r++) begin : words
                assign assembled[r][b*8+:8] = dut.gen_asap7_mask.gen_byte[b].u_byte.mem[r][7:0];
            end
        end
        assign address_error = |wrong;
    end
    for (genvar r = 0; r < 8; r++) begin : check
        assign diff[r] = assembled[r] != gold.mem[r];
    end
    assign array_diff = |diff;
    wire bad_phase = gold.mbist_sub && ((gold.mbist_state < 1) ||
                     (gold.mbist_state > 5) || (!ref_valid && !gold.saved_valid_q));
    assign mismatch = array_diff || bad_phase ||
        {ref_valid,ref_ready,ref_power,ref_done,ref_fail,gold.spare_word,
         gold.mbist_state,gold.mbist_addr,gold.mbist_sub,gold.saved_valid_q,gold.saved_bad_q} !=
        {valid,ready,power,done,fail,dut.spare_word,
         dut.mbist_state,dut.mbist_addr,dut.mbist_sub,dut.saved_valid_q,dut.saved_bad_q} ||
        (ref_valid && ref_data != data) ||
        (dut.asap7_clamped_q && (data != 0 || ref_data != 0));
endmodule
