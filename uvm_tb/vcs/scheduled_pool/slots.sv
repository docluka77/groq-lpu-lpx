`timescale 1ns/1ps
// Independent latency oracle for actual dispatched instructions. Do not
// consume the generated schedule parameters in the monitor.
module scheduled_top;
    import groq_pkg::*;
    import uvm_pkg::*;
    batch_top b();
    for(genvar c=0;c<8;c++)begin: lane
        `define E b.dut.engine
        `define I `E.program_lane[c]
        `define L `E.cluster.gen_chip[c].u_lpu
        localparam int D=(c+1)%8;
        bit [27:1] live;
        logic [31:0] tag[1:27];
        logic [511:0] snapshot;
        logic [127:0] payload;
        int issued,retired;
        int restarted,age;
        bit page;
        always @(posedge b.clk) begin
            if(!b.rst_n)begin age=0;restarted=0;end
            else if(b.dut.tail_load)begin
                if(age || b.dut.fetching || b.dut.pending || b.dut.tile==130 ||
                   b.dut.tx!=3*$countones(b.dut.cohort) || !live)
                    `uvm_fatal("TAIL","invalid page handoff")
                age=1;page=~b.dut.tile[0];restarted++;
            end else if(age)begin
                if(age<=16 && (`I.west.mem_op!==MEM_READ_EAST ||
                   `I.west.mem_base_addr!==16'(32*page+age-1) ||
                   (b.dut.push && b.dut.fill_ready)))
                    `uvm_fatal("WEST","missing or aliased page read")
                if(age>=5 && (`I.mxm.mxm_op!==MXM_LOAD_WEIGHT_B0 ||
                   `I.mxm.imm16!==16'(age-5)))
                    `uvm_fatal("MXM","overlap with a live multiply")
                age=age==20 ? 0 : age+1;
            end
        end
        final $display("TAIL_RESULT chip=%0d restarts=%0d remaining=%0d",c,restarted,age);
        always @(posedge b.clk)begin
            if(!b.rst_n)begin live=0;issued=0;retired=0;end
            else begin
                if(b.fire[c])begin
                    if(live[1] || `E.warm<17 || `I.west.mem_op!==MEM_READ_EAST ||
                       `I.west.mem_base_addr!==b.dut.row[c])
                        `uvm_fatal("ISSUE","load collision or fetch")
                    issued++;
                end
                if((`I.mxm.mxm_op===MXM_ACCUM_CLEAR)!=live[3] ||
                   (`I.mxm.mxm_op===MXM_SYSTOLIC_EXEC)!=live[4] ||
                   `L.mxm_w_out_valid!==live[6] ||
                   (`I.vxm.vxm_op===VXM_QUANT_CLIP)!=live[7] ||
                   (`I.nim.nim_op===NIM_SEND)!=live[11] ||
                   `E.released[D]!==live[15] ||
                   (`E.program_lane[D].east.mem_op===MEM_WRITE_EAST)!=live[23] ||
                   (`E.program_lane[D].east.mem_op===MEM_READ_WEST)!=live[24] ||
                   b.commit[D]!==live[26] || b.dut.response[D]!==live[27])
                    `uvm_fatal("SLOT",$sformatf("dispatch chip=%d live=%h",c,live))
                if(live[7] && (`L.mxm_w_snapshot!==snapshot || $isunknown(snapshot) ||
                   `I.vxm.imm16[6:5]!==tag[7][1:0] || !`L.vxm_op_valid))
                    `uvm_fatal("LIFETIME","overwritten accumulator or wrong byte")
                if(live[6]) snapshot=`L.mxm_w_accum_vec;
                if(live[11] && `I.nim.imm16!==16'(D))
                    `uvm_fatal("ROUTE","wrong destination")
                if((live[23] && `E.program_lane[D].east.mem_base_addr!==16'(tag[23][9:0])) ||
                   (live[24] && `E.program_lane[D].east.mem_base_addr!==16'(tag[24][9:0])))
                    `uvm_fatal("ADDRESS","stale read or write")
                if(live[27])begin
                    if(b.dut.data[D]!==payload || b.dut.ret_tag[D]!==tag[27] || b.dut.source[D]!==3'(c))
                        `uvm_fatal("RETURN","wrong readback, owner or tag")
                    retired++;
                end
                if(live[26]) payload=`E.result[D];
                for(int k=27;k>1;k--)tag[k]=tag[k-1];
                tag[1]=b.dut.tag[c];
                live={live[26:1],b.fire[c]};
            end
        end
        final $display("LIFETIME_RESULT chip=%0d issued=%0d retired=%0d left=%h",c,issued,retired,live);
        `undef L
        `undef I
        `undef E
    end
endmodule
