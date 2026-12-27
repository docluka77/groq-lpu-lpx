`timescale 1ns/1ps
// Exhaustive address test. The host and the checker use different orderings.
// Compare the data after every enabled read, including page changes and
// repeated DMA beat seven. Do not rely on read-during-write behavior.
module tb_native_sram;
    bit clk,we,rd,dma,lut,im_we,im_rd;
    always #5 clk=!clk;
    logic [14:0] address,im_addr;
    logic [11:0] line;
    logic [3:0] beat;
    logic [15:0][10:0] indices;
    wire [1023:0] q;
    wire [143:0] im_q;
    wire [15:0][31:0] entries;
    function automatic logic [127:0] pattern(input int unsigned v);
        return {v^32'hdeadbeef,v*32'd19937,~v,v+32'h25251337};
    endfunction
    function automatic logic [143:0] code(input int unsigned v);
        return {16'(v^32'hca15),pattern(v)};
    endfunction
    groq_banked_sram #(.W(144),.AW(15)) im(.clk(clk),.en_i(im_we||im_rd),.we_i(im_we),
        .addr_i(im_addr),.data_i(code(32'(im_addr))),.data_o(im_q));
    groq_native_params cfg(.clk(clk),.we_i(we),.addr_i(address),.data_i(pattern(32'(address))),
        .rd_i(rd),.line_i(line),.dma_i(dma),.beat_i(beat),.lut_i(lut),
        .index_i(indices),.line_o(q),.lut_o(entries));
    initial begin
        @(negedge clk);
        for(int i=0;i<32768;i++) begin
            we=i<25601;address=15'(i);
            im_we=1;im_addr=15'(i);
            @(negedge clk);
        end
        we=0;im_we=0;im_rd=1;
        for(int i=0;i<32768;i++) begin
            im_addr={i[3:0],i[14:4]};
            rd=i<3072;line=12'(i);
            lut=i<1025;
            for(int j=0;j<16;j++) indices[j]=11'((i+j*67)%1025);
            @(negedge clk);
            if(im_q!==code(32'(im_addr))) $fatal(1,"IMEM %d",im_addr);
            if(rd) for(int k=0;k<8;k++)
                if(q[128*k+:128]!==pattern(i*8+k)) $fatal(1,"stripe %d %d",i,k);
            if(lut) for(int j=0;j<16;j++)
                if(entries[j]!==32'(pattern(24576+int'(indices[j])))) $fatal(1,"LUT %d %d",i,j);
        end
        im_rd=0;rd=1;dma=1;
        for(int chip=0;chip<920;chip++) begin
            line=12'(chip*2);beat=0;
            @(negedge clk); // DESC
            for(int b=0;b<16;b++) begin
                beat=4'(b);
                repeat(b==7 ? 4 : 1) begin
                    if(q[128*beat[2:0]+:128]!==pattern(chip*16+b)) $fatal(1,"DMA %d %d",chip,b);
                    @(negedge clk);
                end
            end
        end
        $display("BANK_PASS imem=32768 lines=3072 lut=16400 dma=17480");
        $finish;
    end
endmodule
