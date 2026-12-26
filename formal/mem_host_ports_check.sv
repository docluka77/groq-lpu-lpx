// Check the actual inputs to all 8 macro instances. No assumptions on
// command/stream validity, byte strobes, data, addresses or AGU state.
// Also check the spare comparator on functional accesses. March sequencing
// and the physical array are outside this proof. In EARLY mode an offer
// can select the address before issue but must not authorize a command.
module mem_host_ports_check #(
    parameter bit COMPACT = 0,
    parameter bit HOST_PORT = 1,
    parameter bit EARLY = 0
) (
    input wire clk, rst_n, rd_offer, wr_offer, host, use_rd, use_wr, mbist,
    input wire issue, cfg,
    input wire [3:0] repair,
    input wire [2:0] repair_addr,
    input wire [1:0] rd_bank, wr_bank, host_bank,
    input wire [2:0] rd_addr, wr_addr, host_addr,
    input wire [127:0] wr_data, host_data,
    input wire [15:0] mask,
    input wire [3:0] sleep_n, ds_n, sd_n,
    output wire control_error, payload_error, agu_error, read_error
);
    wire qualified = !EARLY || issue;
    wire rd = qualified && rd_offer;
    wire wr = qualified && wr_offer;
    wire configure = EARLY && issue && cfg;
    wire conflict;
    groq_mem_slice #(.NUM_BANKS(4), .BANK_ID_W(2), .BANK_ADDR_W(3),
                     .BANK_DEPTH(8), .HOST_WRITE_PORT(HOST_PORT), .EARLY_WRITE_ADDR(EARLY)
`ifdef SYNTH_ASAP7_SRAM
                     , .ASAP7_FULL_WORD_ONLY(COMPACT)
`endif
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .rd_agu_cfg_load(configure), .rd_agu_mode(host_bank), .rd_agu_base(rd_addr),
        .rd_agu_stride0('0), .rd_agu_stride1('0), .rd_agu_count0('0),
        .rd_agu_count1('0), .rd_agu_use(use_rd),
        .wr_agu_cfg_load(configure), .wr_agu_mode(host_bank), .wr_agu_base(wr_addr),
        .wr_agu_stride0('0), .wr_agu_stride1('0), .wr_agu_count0('0),
        .wr_agu_count1('0), .wr_agu_use(use_wr),
        .stream_in_offer(wr_offer),
        .stream_in_valid(wr), .stream_in_bank(wr_bank), .stream_in_addr(wr_addr),
        .stream_in_data(wr_data), .stream_in_bwe_n(mask),
        .rd_req_valid(rd), .rd_req_bank(rd_bank), .rd_req_addr(rd_addr),
        .bank_slp_n(sleep_n), .bank_ds_n(ds_n), .bank_sd_n(sd_n), .bank_repair_en(repair),
        .bank_repair_addr(repair_addr), .mbist_en(mbist), .err_inject_en(1'b0),
        .err_inject_mask('0), .bank_conflict_error(conflict),
        .host_wr_en(host), .host_wr_bank(host_bank),
        .host_wr_addr(host_addr), .host_wr_data(host_data)
    );

    // Generate the parity columns algorithmically from Hamming positions.
    function automatic logic [71:0] encoded(input logic [63:0] word);
        logic [6:0] p;
        int i;
        i = 0;
        p = '0;
        for (int pos = 1; pos <= 71; pos++) begin
            if ((pos & (pos - 1)) != 0) begin
                p = p ^ ({7{word[i]}} & 7'(pos));
                i++;
            end
        end
        encoded = {^word ^ ^p, p, word};
    endfunction
    wire [3:0] rmask = rd ? 4'b1 << rd_bank : 0;
    wire [3:0] wmask = wr ? 4'b1 << wr_bank : 0;
    wire [3:0] hmask = HOST_PORT && host ? 4'b1 << host_bank : 0;
    wire [3:0] conflict_bits = (rmask & wmask) | (hmask & (rmask | wmask));
    // Independently derive the next read-valid bit from available banks.
    logic valid_ref;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            valid_ref <= 1'b0;
        else
            valid_ref <= !mbist && (|(rmask & ~(wmask | hmask) & sleep_n & ds_n & sd_n));
    end
    logic [1:0] bank_ref;
    always_ff @(posedge clk or negedge rst_n)
        if (!rst_n) bank_ref <= '0;
        else bank_ref <= rd_bank;
    assign read_error = dut.stream_out_valid != valid_ref || dut.rd_pipe_bank_q != bank_ref;
    wire [7:0] bad_pin, bad_data;
    assign control_error = (conflict != (|conflict_bits)) || (|bad_pin);
    assign payload_error = |bad_data;
    assign agu_error = dut.u_wr_agu.step_en != (use_wr && (|(wmask & ~hmask))) ||
                       dut.u_wr_agu.gather_offset_in != wr_addr ||
                       dut.u_rd_agu.step_en != (use_rd && rd) ||
                       dut.u_rd_agu.gather_offset_in != rd_addr ||
                       dut.u_rd_agu.cfg_load != configure || dut.u_wr_agu.cfg_load != configure;
    for (genvar b = 0; b < 4; b++) begin : banks
        wire we = hmask[b] || wmask[b];
        wire selected = hmask[b] || (wmask[b] && !(COMPACT && (|mask))) ||
                        (rmask[b] && !we);
        wire [2:0] ref_addr = hmask[b] ? host_addr :
                              wmask[b] ? (use_wr ? dut.u_wr_agu.addr_out : wr_addr) :
                                         (use_rd ? dut.u_rd_agu.addr_out : rd_addr);
        for (genvar w = 0; w < 2; w++) begin : lanes
            wire [7:0] ignored = hmask[b] ? 8'h00 : mask[w*8+:8];
            wire [71:0] word = hmask[b] ? encoded(host_data[w*64+:64]) :
                                           encoded(wr_data[w*64+:64]);
            wire ce_n = dut.gen_banks[b].gen_sub_macro[w].u_sram_macro.ce_n;
            wire we_n = dut.gen_banks[b].gen_sub_macro[w].u_sram_macro.we_n;
            wire [8:0] bwe_n = dut.gen_banks[b].gen_sub_macro[w].u_sram_macro.bwe_n;
            wire [2:0] addr = dut.gen_banks[b].gen_sub_macro[w].u_sram_macro.addr;
            wire [71:0] actual = dut.gen_banks[b].gen_sub_macro[w].u_sram_macro.wdata;
            wire spare = dut.gen_banks[b].gen_sub_macro[w].u_sram_macro.hit_spare;
            wire spare_ref = repair[b] && (repair_addr == ref_addr);
            assign bad_pin[2*b+w] = (ce_n != !selected) || (we_n != !we) ||
                                     (selected && addr != ref_addr) ||
                                     (selected && !mbist && spare != spare_ref) ||
                                     (selected && we && bwe_n != {&ignored, ignored});
            assign bad_data[2*b+w] = selected && we && (word != actual);
        end
    end
endmodule
