`include "groq_banked_sram.sv"
// Scheduled INT8 matrix-vector service for the eight-chip Dragonfly.
// Load MEM_W via DMA while stopped. Rows 0..15 hold the weight matrix
// (one input lane per row). Start once, after the DMA completion interrupt.
// Each source holds {dst,row,tag} until accepted. The per-destination
// reservation travels with the static schedule until real MEM_E readback.
// A fatal timing or integrity error invalidates the epoch until reset.
// In ACC_BYTES mode the low two tag bits select the byte of each
// signed 32-bit accumulator to send. Default Q5 rounding is unchanged.
module groq_matvec_cluster #(parameter bit ACC_BYTES=0, LOCAL_FILL=0, PING=0, EARLY_ISSUE=0, DENSE=0, TAIL_LOAD=0, SINGLE_PASS=0, FAST_II1=0, ACT_BANK=0, WEST_EJECT=0, SPLIT_WT_BANK=0, P_PROGRAM=0) (
    input logic clk, rst_n, start_i, rearm_i,
    output logic rearm_ready_o,
    input logic [2:0] dma_chip_i,
    input logic dma_desc_valid_i, dma_data_valid_i,
    input logic [127:0] dma_desc_i, dma_data_i,
    input logic [15:0] dma_parity_i,
    output logic dma_desc_ready_o, dma_data_ready_o, dma_done_o,
    input logic [7:0] link_delay_i, inject_crc_i,
    input logic [7:0] req_valid_i,
    output logic [7:0] req_ready_o,
    input logic [7:0][2:0] req_dst_i,
    input logic [7:0][9:0] req_row_i,
    input logic [7:0][31:0] req_tag_i,
    output logic [7:0] rsp_valid_o,
    input logic [7:0] rsp_ready_i,
    output logic [7:0][2:0] rsp_src_o,
    output logic [7:0][31:0] rsp_tag_o,
    output logic [7:0][127:0] rsp_data_o,
    output logic [7:0] commit_o, crc_o,
    output logic issue_slot_o, fatal_o,
    input logic local_write_i,output logic local_ready_o,
    input logic [5:0] local_row_i,
    input logic [7:0][127:0] local_data_i, input logic ping_i,tail_load_i,
    input logic [1:0] local_bank_i `ifndef SYNTHESIS = 2'd0 `endif,
    input logic imem_we_i `ifndef SYNTHESIS = 1'b0 `endif,
    input logic [10:0] imem_addr_i `ifndef SYNTHESIS = '0 `endif,
    input logic [143:0] imem_data_i `ifndef SYNTHESIS = '0 `endif
);
    import groq_pkg::*;
    // BEGIN generated matrix schedule
    localparam int AT_FETCH=0;
    localparam int AT_EXEC=4;
    localparam int AT_ACC=6;
    localparam int AT_QUANT=7;
    localparam int AT_SEND=11;
    localparam int AT_RELEASE=15;
    localparam int AT_WRITE=23;
    localparam int AT_READ=24;
    localparam int AT_COMMIT=26;
    localparam int AT_REPLY=27;
    localparam int AT_CLEAR=3;
    localparam int AT_REPLAY=12;
    localparam int AT_REARM=16;
    localparam int READBACK=26;
    localparam int AT_FIRST_WARM=17;
    localparam int AT_FAST_II=2;
    localparam int AT_BASE_II=4;
    // END generated matrix schedule
    // Validate the generated transport timing before elaborating its consumers.
    if (AT_FETCH!=0 || AT_ACC!=AT_EXEC+2 || AT_COMMIT!=READBACK ||
        AT_REPLY!=AT_COMMIT+1 || AT_REPLAY!=AT_SEND+1) begin : invalid_transport
        initial $fatal(1,"inconsistent transport schedule");
    end
    localparam int MAX_PIPE=READBACK;
    localparam int EFF_READBACK=WEST_EJECT ? 17 : READBACK;
    localparam int AT_SINK=WEST_EJECT ? 17 : AT_WRITE;
    logic [7:0][NUM_SLICES-1:0][VLIW_INSTR_BITS-1:0] instruction, unused_autonomous_ops;
    logic [7:0] up, sent, released, sync_error, ded, sink, readback;
    logic [7:0][127:0] result;
    logic [7:0][2:0] routed;
    logic dbusy, desc_ready, data_ready, parity_error, started;
    logic [5:0] warm;
    logic primed;
    wire tail_start=TAIL_LOAD && DENSE && EARLY_ISSUE && PING && LOCAL_FILL && ACC_BYTES && tail_load_i;
    logic [15:0] tick;
    logic [7:0][7:0] grant;
    logic [7:0] port_error;
    logic [7:0] src_valid [0:AT_SEND];
    logic [7:0][2:0] dest [0:AT_SEND];
    logic [7:0][1:0] plane [0:AT_QUANT];
    for(genvar s=0;s<8;s++) begin : select_byte
        assign plane[0][s]=req_tag_i[s][1:0];
    end
    always_ff @(posedge clk)
        for(int k=1;k<=AT_QUANT;k++) plane[k]<=plane[k-1]; // qualified by src_valid
    logic [7:0] due [0:MAX_PIPE];
    logic [7:0][34:0] meta [0:MAX_PIPE];
    assign dma_desc_ready_o = !started && desc_ready;
    assign dma_data_ready_o = !started && data_ready;
    // Reprogram only after the last scheduled read and external retirement.
    // A pending rearm stops new admissions but never suppresses drain.
    always_comb begin
        rearm_ready_o = started && (primed ? int'(warm)>=AT_REARM : warm==32) && !fatal_o && !(|rsp_valid_o);
        for(int k=1;k<=EFF_READBACK;k++)
            if (|due[k]) rearm_ready_o=0;
    end
    // Final weight reaches MXM at warm=19. At issue+3 the clear
    // operation must see the first free MXM slot (warm >= 20).
    wire issue_warm=EARLY_ISSUE && PING && LOCAL_FILL ? int'(warm)>=AT_FIRST_WARM : warm==32;
    // The decode pool has zero extra link delay, a fixed permutation
    // and an always-ready reducer. At II=2 up to 14 credits are live
    // between issue and consumption at +27. Leave odd slots for replay.
    localparam bit FAST=DENSE && ACC_BYTES && LOCAL_FILL && PING;
    localparam bit FAST_1=FAST_II1 && SINGLE_PASS && FAST;
    localparam int RET_LG_DEPTH=FAST_1 ? 5 : (FAST ? 4 : 3);
    wire grid=FAST_1 ? 1'b1 :
              FAST   ? (int'(tick) & (AT_FAST_II-1))==0 :
                       (int'(tick) & (AT_BASE_II-1))==0;
    assign issue_slot_o = !rearm_i && !primed && started && issue_warm && &up && !fatal_o && grid;
    always_comb begin
        req_ready_o = '0;
        for (int d=0; d<8; d++) req_ready_o |= grant[d];
    end
    assign src_valid[0] = req_valid_i & req_ready_o;
    assign dest[0] = req_dst_i;
    for (genvar d=0;d<8;d++) begin : endpoint
        logic [7:0] requests;
        logic [34:0] selected;
        for (genvar s=0;s<8;s++) begin : request_source
            assign requests[s] = req_valid_i[s] && req_dst_i[s]==3'(d);
        end
        always_comb begin
            selected='0;
            for (int s=0;s<8;s++)
                if (grant[d][s]) selected={3'(s),req_tag_i[s]};
        end
        assign due[0][d] = |grant[d];
        assign meta[0][d] = selected;
        assign commit_o[d] = readback[d] && due[EFF_READBACK][d] && !fatal_o;
        groq_retire_port #(.LG_DEPTH(RET_LG_DEPTH)) port(.clk(clk),.rst_n(rst_n),.issue_slot_i(issue_slot_o),
            .request_i(requests),.grant_o(grant[d]),.commit_i(commit_o[d]),
            .word_i({meta[EFF_READBACK][d],result[d]}),.valid_o(rsp_valid_o[d]),
            .ready_i(rsp_ready_i[d]),.word_o({rsp_src_o[d],rsp_tag_o[d],rsp_data_o[d]}),
            .fault_o(port_error[d]));
    end
    // Programmable profile for linear32: one shared 8-slot bundle per
    // cycle. Align the first activation to the actual RealSync grant.
    // Thereafter the PC advances every cycle, including pipeline drain.
    // The reservation and readback monitors above stay independent.
    logic schedule_error;
    if (P_PROGRAM) begin : compiled
        wire [7:0][143:0] code;
        logic [7:0] pc;
        wire align_wait=pc==32 && !(&src_valid[0]);
        wire expect_fire=pc>=32 && pc<=220 && pc[1:0]==0 && !align_wait;
        initial if(!ACC_BYTES || LOCAL_FILL || PING || DENSE || SINGLE_PASS ||
                   ACT_BANK || WEST_EJECT || SPLIT_WT_BANK)
            $fatal(1,"programmed II=4 requires the linear32 transport profile");
        wire [7:0] next_pc=(!started || (rearm_i && rearm_ready_o)) ? 8'd0 :
            (!align_wait && pc!=255) ? pc+1'b1 : pc;
        always_ff @(posedge clk or negedge rst_n)
            if(!rst_n) pc<=0;
            else pc<=next_pc;
        for(genvar k=0;k<8;k++) begin : kernel
            wire wr=imem_we_i && !started && imem_addr_i[2:0]==3'(k);
            groq_banked_sram #(.W(144),.AW(11)) bank(
                .clk(clk),.en_i(wr || !imem_we_i),.we_i(wr),
                .addr_i({3'b0,wr ? imem_addr_i[10:3] : next_pc}),
                .data_i(imem_data_i),.data_o(code[k]));
        end
        assign schedule_error=(started && (imem_we_i || src_valid[0]!={8{expect_fire}}));
        for(genvar s=0;s<8;s++) begin : broadcast
            for(genvar h=0;h<8;h++) begin : slots
                groq_vliw_instr_t op;
                always_comb begin
                    op='0;
                    if(started && !align_wait) begin
                        op=code[h];
                        // A NIM destination in the shared image is a ring displacement.
                        if(h==SLICE_NIM && op.nim_op==NIM_SEND)
                            op.imm16[2:0]=op.imm16[2:0]+3'(s);
                    end
                    instruction[s][h]=op;
                end
            end
        end
    end else begin : autonomous
        assign instruction=unused_autonomous_ops;
        assign schedule_error=0;
    end
    for (genvar s=0;s<8;s++) begin : program_lane
        groq_vliw_instr_t west, mxm, vxm, nim, east;
        always_comb begin
            west='0; mxm='0; vxm='0; nim='0; east='0;
            west.target_slice=4'(SLICE_MEM_W);
            mxm.target_slice=4'(SLICE_MXM_W);
            vxm.target_slice=4'(SLICE_VXM);
            nim.target_slice=4'(SLICE_NIM);
            east.target_slice=4'(SLICE_MEM_E);
            // West SRAM -> east stream 2 -> weights or activations.
            west.dst_stream=2;
            if (started && warm<16) begin
                west.mem_op=MEM_READ_EAST;
                west.mem_base_addr=SPLIT_WT_BANK
                    ? {4'd0, ((ping_i ^ primed) ? 2'd2 : 2'd0), 10'(warm)}
                    : (16'(warm)+(PING && (ping_i ^ primed) ? 32 : 0));
            end else if (src_valid[0][s] && (!SINGLE_PASS || plane[0][s]==2'd0)) begin
                west.mem_op=MEM_READ_EAST;
                west.mem_base_addr=ACT_BANK ? {4'd0,2'd1,req_row_i[s]} : 16'(req_row_i[s]);
            end
            if (warm>=4 && warm<20) begin
                mxm.mxm_op=MXM_LOAD_WEIGHT_B0;
                mxm.src_stream_b=2;
                mxm.imm16=16'(warm)-4;
            end else if (src_valid[AT_CLEAR][s] && (!SINGLE_PASS || plane[AT_CLEAR][s]==2'd0)) begin
                mxm.mxm_op=MXM_ACCUM_CLEAR;
            end else if (src_valid[AT_EXEC][s] && (!SINGLE_PASS || plane[AT_EXEC][s]==2'd0)) begin
                mxm.mxm_op=MXM_SYSTOLIC_EXEC;
                mxm.src_stream_a=2;
                mxm.dst_dir_west=1;
                mxm.dst_stream=1;
            end
            // Consume the full signed 32-bit accumulator at VXM. Shift
            // by five and round ties to even, then saturate to INT8.
            if (src_valid[AT_QUANT][s]) begin
                vxm.vxm_op=VXM_QUANT_CLIP;
                vxm.prec_mode=ACC_BYTES ? PREC_ACC_BYTE : prec_mode_e'(PREC_INT8_RNE);
                vxm.src_stream_a=17;
                vxm.dst_dir_west=1;
                vxm.dst_stream=3;
                vxm.imm16[8:5]=ACC_BYTES ? {2'b10,plane[AT_QUANT][s]} : {1'b1,3'd5};
                vxm.imm16[10]=SINGLE_PASS && ACC_BYTES && (plane[AT_QUANT][s]!=2'd0);
            end
            if (src_valid[AT_SEND][s]) begin
                nim.nim_op=NIM_SEND;
                nim.src_stream_a=19;
                nim.imm16=16'(dest[AT_SEND][s]);
            end
            // NIM release at +15, then either West-hemisphere direct eject at Hop 1 (+17)
            // or seven eastward fabric hops to MEM_E (+23/+24).
            if (!WEST_EJECT) begin
                if (FAST_1 && due[AT_WRITE][s] && due[AT_READ][s]) begin
                    east.mem_op=MEM_RW_DUAL_BANK;
                    east.src_stream_a=0;
                    east.dst_stream=15;
                    east.dst_dir_west=1;
                    east.mem_base_addr={4'd0,1'b0,tick[0],meta[AT_WRITE][s][9:0]};
                    east.mem_stride={4'd0,meta[AT_READ][s][9:8],1'b0,~tick[0]};
                    east.vec_length=meta[AT_READ][s][7:0];
                end else if (due[AT_WRITE][s]) begin
                    east.mem_op=MEM_WRITE_EAST;
                    east.src_stream_a=0;
                    east.mem_base_addr=FAST_1 ? {4'd0,1'b0,tick[0],meta[AT_WRITE][s][9:0]}
                                              : 16'(meta[AT_WRITE][s][9:0]);
                end else if (due[AT_READ][s]) begin
                    east.mem_op=MEM_READ_WEST;
                    east.dst_stream=15;
                    east.dst_dir_west=1;
                    east.mem_base_addr=FAST_1 ? {4'd0,1'b0,~tick[0],meta[AT_READ][s][9:0]}
                                              : 16'(meta[AT_READ][s][9:0]);
                end
            end
            unused_autonomous_ops[s]='0;
            unused_autonomous_ops[s][SLICE_MEM_W]=west;
            unused_autonomous_ops[s][SLICE_MXM_W]=mxm;
            unused_autonomous_ops[s][SLICE_VXM]=vxm;
            unused_autonomous_ops[s][SLICE_NIM]=nim;
            unused_autonomous_ops[s][SLICE_MEM_E]=east;
        end
    end
    logic [7:0] expected_send;
    logic [7:0][2:0] expected_route;
    logic wrong_route;
    always_comb begin
        wrong_route=0;
        for (int s=0;s<8;s++)
            if (sent[s] && routed[s]!=expected_route[s]) wrong_route=1;
    end
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tick<=0; primed<=0; started<=0; warm<=0; fatal_o<=0;
            expected_send<=0; expected_route<='0;
            for(int k=1;k<=AT_SEND;k++) begin src_valid[k]<='0; dest[k]<='0; end
            for(int k=1;k<=MAX_PIPE;k++) begin due[k]<='0; meta[k]<='0; end
        end else begin
            tick<=tick+1'b1;
            if (tail_start) begin
                // Older tags, their replay slots and return credits stay live.
                primed<=1;
                warm<=0;
                if(!started || primed || |src_valid[0] || warm<20) fatal_o<=1;
            end else if (rearm_i && rearm_ready_o) begin
                // The last four MXM loads are still in the fabric. Leave
                // the ICU running and keep counting during activation fill.
                primed<=0;
                started<=primed;
                warm<=primed ? (warm<32 ? warm+1'b1 : warm) : 0;
            end else begin
                if (start_i && !dbusy && &up) started<=1;
                if (started && warm<32) warm<=warm+1'b1;
            end
            expected_send<=src_valid[AT_SEND]; expected_route<=dest[AT_SEND];
            for(int k=1;k<=AT_SEND;k++) begin src_valid[k]<=src_valid[k-1]; dest[k]<=dest[k-1]; end
            for(int k=1;k<=MAX_PIPE;k++) begin due[k]<=due[k-1]; meta[k]<=meta[k-1]; end
            if (schedule_error || parity_error || |ded || |sync_error || |port_error || wrong_route ||
                sent!=expected_send || released!=due[AT_RELEASE] || sink!=due[AT_SINK] || readback!=due[EFF_READBACK])
                fatal_o<=1;
        end
    end
    wire [7:0][7:0][15:0] unused_chip_pc_slice;
    wire [7:0][7:0] unused_chip_slice_halted;
    wire  unused_dma_window_stall;
    wire [7:0] unused_dma_completed_desc_cnt;
    wire [15:0] unused_dma_beats_transferred;
    wire  unused_cluster_all_halted;
    wire  unused_cluster_any_barrier;
    wire [7:0] unused_cluster_ecc_single_err;
    wire [7:0][127:0] unused_cluster_nim_rx_data;
    wire fill_ok;
    assign local_ready_o=fill_ok && (!started || PING);
    groq_dragonfly_8chip_cluster #(.P_LOCAL_FILL(LOCAL_FILL),.P_SNAPSHOT(FAST),.P_WEST_EJECT(WEST_EJECT)) cluster(
        .local_ready_o(fill_ok),.local_write_i(local_write_i && (!started || PING)),.local_row_i(local_row_i),.local_data_i(local_data_i),.local_bank_i(local_bank_i),
        .chip_pc_slice_o(unused_chip_pc_slice),.chip_slice_halted_o(unused_chip_slice_halted),.dma_window_stall_o(unused_dma_window_stall),
        .dma_completed_desc_cnt_o(unused_dma_completed_desc_cnt),.dma_beats_transferred_o(unused_dma_beats_transferred),
        .cluster_all_halted_o(unused_cluster_all_halted),.cluster_any_barrier_o(unused_cluster_any_barrier),
        .cluster_ecc_single_err_o(unused_cluster_ecc_single_err),.cluster_nim_rx_data_o(unused_cluster_nim_rx_data),
        .clk(clk),.rst_n(rst_n),.chip_icu_enable_i({8{started}}),
        .chip_imem_vliw_bundle_i(instruction),.global_cycle_i(tick),
        .dma_target_chip_i(dma_chip_i),.dma_bcast_all_chips_i(1'b0),.dma_vliw_sram_busy_i(1'b0),
        .dma_desc_push_valid_i(dma_desc_valid_i && !started),.dma_desc_push_data_i(dma_desc_i),
        .dma_desc_push_ready_o(desc_ready),.dma_payload_valid_i(dma_data_valid_i && !started),
        .dma_payload_data_i(dma_data_i),.dma_payload_parity_i(dma_parity_i),
        .dma_payload_ready_o(data_ready),.dma_done_irq_o(dma_done_o),.dma_busy_o(dbusy),
        .dma_parity_err_o(parity_error),.cluster_route_mode_i('0),.ring_dir_west_i('0),
        .congestion_mask_i('0),.butterfly_stage_i('0),.pcs_link_enable_i(1'b1),
        .pcs_scramble_en_i(1'b1),.pcs_rx_ts1_seen_i(1'b1),.pcs_rx_ts2_seen_i(1'b1),
        .pcs_deskew_done_i(1'b1),.pcs_retrain_req_i(1'b0),.link_delay_en_i(link_delay_i),
        .expected_flight_cycles_i(16'd4),.pcs_err_inject_en_i(inject_crc_i),.pcs_err_inject_mask_i(16'h1),
        .mem_err_inject_en_i('0),.mem_err_inject_mask_i('0),.cluster_pcs_link_up_o(up),
        .cluster_crc16_err_o(crc_o),.cluster_realsync_err_o(sync_error),
        .cluster_ecc_double_err_o(ded),.cluster_c2c_tx_valid_o(sent),
        .cluster_deskew_release_o(released),.cluster_routed_dst_o(routed),
        .cluster_sink_valid_o(sink),.cluster_readback_valid_o(readback),.cluster_readback_data_o(result));
endmodule
