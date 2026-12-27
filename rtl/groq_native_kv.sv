// Four ordinary 128-bit SECDED MEM slices. One logical row holds one
// rotated key and one value, eight signed Q12 lanes apiece. Layer and
// position select the row. Grouped-query head pair selects the bank.
module groq_native_kv(
    input logic clk,rst_n,write_i,read_i,
    input logic [2:0] layer_i,
    input logic [3:0] pos_i,
    input logic [1:0] group_i,
    input logic [511:0] data_i,
    output logic [511:0] data_o,
    output logic valid_o,fault_o
);
    wire [3:0] valid,conflict,ded,unused_sec;
    assign valid_o=&valid;
    assign fault_o=|conflict || |ded || (|valid && !(&valid));
    for(genvar i=0;i<4;i++) begin : stripe
        wire unused_rd_done,unused_wr_done,unused_bist,unused_fail;
        wire [15:0] unused_syndrome;
        groq_mem_slice #(.BANK_ADDR_W(7),.BANK_DEPTH(128)
`ifdef SYNTH_ASAP7_SRAM
            // Host/MBIST disabled, all 16 byte strobes always active.
            ,.ASAP7_FULL_WORD_ONLY(1'b1)
`endif
        ) mem(
            .clk(clk),.rst_n(rst_n),
            .rd_agu_cfg_load(1'b0),.rd_agu_mode('0),.rd_agu_base('0),.rd_agu_stride0('0),
            .rd_agu_stride1('0),.rd_agu_count0('0),.rd_agu_count1('0),.rd_agu_use(1'b0),
            .wr_agu_cfg_load(1'b0),.wr_agu_mode('0),.wr_agu_base('0),.wr_agu_stride0('0),
            .wr_agu_stride1('0),.wr_agu_count0('0),.wr_agu_count1('0),.wr_agu_use(1'b0),
            .stream_in_valid(write_i),.stream_in_offer(write_i),.stream_in_bank(group_i),
            .stream_in_addr({layer_i,pos_i}),.stream_in_data(data_i[128*i+:128]),.stream_in_bwe_n('0),
            .rd_req_valid(read_i),.rd_req_bank(group_i),.rd_req_addr({layer_i,pos_i}),
            .stream_out_valid(valid[i]),.stream_out_data(data_o[128*i+:128]),
            .bank_slp_n('1),.bank_ds_n('1),.bank_sd_n('1),.bank_repair_en('0),.bank_repair_addr('0),
            .mbist_en(1'b0),.mbist_done(unused_bist),.mbist_fail(unused_fail),
            .err_inject_en(1'b0),.err_inject_mask('0),.bank_conflict_error(conflict[i]),
            .ecc_single_err(unused_sec[i]),.ecc_double_err(ded[i]),.ecc_syndrome(unused_syndrome),
            .rd_tile_done(unused_rd_done),.wr_tile_done(unused_wr_done),
            .host_wr_en(1'b0),.host_wr_bank('0),.host_wr_addr('0),.host_wr_data('0));
    end
endmodule
