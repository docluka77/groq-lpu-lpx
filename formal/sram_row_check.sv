// The unreset array may start with any content, common to both designs.
// Compare every sequential bit as well as every visible port.
module sram_row_check (
    input wire clk, rst_n, ce_n, we_n,
    input wire [8:0] bwe_n,
    input wire [2:0] addr,
    input wire [71:0] wdata,
    input wire slp_n, ds_n, sd_n, repair_en, mbist_en,
    input wire [2:0] repair_addr,
    output wire array_diff, mismatch, legacy_mismatch, capture
);
    wire [71:0] old_rd, new_rd;
    wire old_valid, new_valid, old_ready, new_ready;
    wire old_done, new_done, old_fail, new_fail;
    wire [1:0] old_power, new_power;
    base_sram_macro_sp #(.DEPTH(8), .ADDR_W(3)) ref_store (
        .rdata(old_rd), .rvalid(old_valid), .sram_ready(old_ready),
        .pwr_mode(old_power), .mbist_done(old_done), .mbist_fail(old_fail), .*
    );
    groq_sram_macro_sp #(.DEPTH(8), .ADDR_W(3)) dut (
        .rdata(new_rd), .rvalid(new_valid), .sram_ready(new_ready),
        .pwr_mode(new_power), .mbist_done(new_done), .mbist_fail(new_fail), .*
    );
    wire [7:0] word_diff;
    for (genvar a = 0; a < 8; a++) begin : gen_compare
        assign word_diff[a] = ref_store.mem[a] != dut.mem[a];
    end
    assign array_diff = |word_diff;
    wire old_state_diff = array_diff ||
        {old_rd, old_valid, old_power, old_ready, old_done,
         ref_store.spare_word, ref_store.mbist_state, ref_store.mbist_addr, ref_store.mbist_sub} !=
        {new_rd, new_valid, new_power, new_ready, new_done,
         dut.spare_word, dut.mbist_state, dut.mbist_addr, dut.mbist_sub};
    // The previous sticky output is incorrect for a paused compare. All
    // other state and pin comparisons stay active even in the paused case.
    assign capture = mbist_en && !old_ready && ref_store.mbist_sub && old_valid;
    assign legacy_mismatch = old_state_diff || (old_fail != new_fail) || dut.saved_valid_q;

    // Full-word oracle, independent of the implementation's saved verdict.
    logic [71:0] snapshot;
    logic pending, expected_fail;
    wire [71:0] sample_word = pending ? snapshot : old_rd;
    wire [2:0] phase = ref_store.mbist_state;
    wire compare_beat = ref_store.mbist_sub && phase >= 1 && phase <= 5;
    logic bad_sample;
    always_comb begin
        case (phase)
            3'd2, 3'd4: bad_sample = !(&sample_word);
            default:    bad_sample = |sample_word;
        endcase
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            snapshot <= '0;
            pending <= 0;
            expected_fail <= 0;
        end else if (!mbist_en) begin
            pending <= 0;
            expected_fail <= 0;
        end else if (old_ready) begin
            pending <= 0;
            if (compare_beat && bad_sample) expected_fail <= 1;
        end else if (old_valid && ref_store.mbist_sub) begin
            snapshot <= old_rd;
            pending <= 1;
        end
    end
    assign mismatch = old_state_diff || (new_fail != expected_fail) ||
                      (dut.saved_valid_q != pending) ||
                      (pending && (dut.saved_bad_q != bad_sample));
endmodule
