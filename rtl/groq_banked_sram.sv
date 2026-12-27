`ifndef GROQ_BANKED_SRAM_SV
`define GROQ_BANKED_SRAM_SV
// One synchronous port. A write owns the entire port and invalidates Q.
// Only the selected 2K page is enabled. Register the page with the read.
module groq_banked_sram #(parameter int W=144, AW=11)(
    input logic clk,en_i,we_i,
    input logic [AW-1:0] addr_i,
    input logic [W-1:0] data_i,
    output logic [W-1:0] data_o
);
`ifdef SYNTH_ASAP7_SRAM
    localparam int MW=39;
`elsif GROQ_NATIVE_IHP
    localparam int MW=64;
`else
    localparam int MW=0;
`endif
    if(MW==0) begin : inferred
        logic [W-1:0] mem[0:(1<<AW)-1];
        always_ff @(posedge clk) if(en_i) begin
            if(we_i) mem[addr_i]<=data_i;
            else data_o<=mem[addr_i];
        end
    end else begin : hard
        localparam int PAGES=1<<(AW-11), PW=AW>11 ? AW-11 : 1;
        localparam int COLS=(W+MW-1)/(MW==0 ? 1 : MW);
        wire [PW-1:0] page=PW'(addr_i>>11);
        wire [W-1:0] rows[0:PAGES-1];
        if(PAGES==1) begin : single_page
            assign data_o=rows[0];
        end else begin : select_page
            logic [PW-1:0] page_q;
            always_ff @(posedge clk) if(en_i && !we_i) page_q<=page;
            assign data_o=rows[page_q];
        end
        for(genvar p=0;p<PAGES;p++) begin : depth
            wire ce=en_i && page==$unsigned(PW'(p));
            wire [COLS*MW-1:0] d=(COLS*MW)'(data_i);
            wire [COLS*MW-1:0] unused_padded_q;
            assign rows[p]=unused_padded_q[W-1:0];
            for(genvar c=0;c<COLS;c++) begin : width
`ifdef SYNTH_ASAP7_SRAM
                fakeram7_2048x39 ram(.clk(clk),.ce_in(ce),.we_in(we_i),
                    .addr_in(addr_i[10:0]),.wd_in(d[c*MW+:MW]),.rd_out(unused_padded_q[c*MW+:MW]));
`elsif GROQ_NATIVE_IHP
                RM_IHPSG13_1P_2048x64_c2_bm_bist ram(
                    .A_CLK(clk),.A_MEN(ce),.A_WEN(we_i),.A_REN(!we_i),
                    .A_ADDR(addr_i[10:0]),.A_DIN(d[c*MW+:MW]),.A_DLY(1'b1),
                    .A_DOUT(unused_padded_q[c*MW+:MW]),.A_BM('1),
                    .A_BIST_CLK(1'b0),.A_BIST_EN(1'b0),.A_BIST_MEN(1'b0),
                    .A_BIST_WEN(1'b0),.A_BIST_REN(1'b0),.A_BIST_ADDR('0),
                    .A_BIST_DIN('0),.A_BIST_BM('0));
`endif
            end
        end
    end
endmodule
`endif
