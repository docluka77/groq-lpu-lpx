// Functional checks on unmodified global-route exports with ASAP7 cell models.
module tb_matrix_memory;
  logic clk=0, rst_n=0, wr=0, rd=0;
  logic [11:0] index;
  logic [143:0] inject, payload;
  wire [15:0] syndrome;
  wire [127:0] result;
  wire valid, single_e, double_e, conflict;
  wire [143:0] word;
  bit flip;
  always #5 clk=~clk;

  function automatic logic [143:0] sample(input int i);
    logic [31:0] v;
    v=32'(i+1)*32'h9e3779b9;
    return {v[15:0]^v[31:16],v^32'h8a9d1307,~v,{v[23:0],v[31:24]},v};
  endfunction

`ifdef KERNEL
  `DUT dut(.clk(clk),.en_i(wr|rd),.we_i(wr),.data_i(payload),
           .addr_i(index[10:0]),.data_o(word));
`else
  `DUT dut(.clk(clk),.rst_n(rst_n),
    .rd_agu_cfg_load(1'b0),.rd_agu_mode('0),.rd_agu_base('0),.rd_agu_use(1'b0),
    .rd_agu_stride0('0),.rd_agu_stride1('0),.rd_agu_count0('0),.rd_agu_count1('0),
    .wr_agu_cfg_load(1'b0),.wr_agu_mode('0),.wr_agu_base('0),.wr_agu_use(1'b0),
    .wr_agu_stride0('0),.wr_agu_stride1('0),.wr_agu_count0('0),.wr_agu_count1('0),
    .stream_in_valid(wr),.stream_in_offer(wr),.stream_in_bwe_n('0),
    .stream_in_bank(index[11:10]),.stream_in_addr(index[9:0]),.stream_in_data(payload[127:0]),
    .rd_req_valid(rd),.rd_req_bank(index[11:10]),.rd_req_addr(index[9:0]),
    .stream_out_valid(valid),.stream_out_data(result),.bank_slp_n('1),.bank_ds_n('1),.bank_sd_n('1),
    .bank_repair_en('0),.bank_repair_addr('0),.mbist_en(1'b0),.mbist_done(),.mbist_fail(),
    .err_inject_en(|inject),.err_inject_mask(inject),.bank_conflict_error(conflict),
    .ecc_single_err(single_e),.ecc_double_err(double_e),.ecc_syndrome(syndrome),
    .rd_tile_done(),.wr_tile_done(),.host_wr_en(1'b0),.host_wr_bank('0),.host_wr_addr('0),.host_wr_data('0));

  // Derive Hamming position by skipping powers of two, independently of the RTL table.
  function automatic logic [7:0] error_code(input int b);
    int n;
    if(b==71) return 8'h80;
    if(b>=64) return 8'h80 | (8'h01<<(b-64));
    n=0;
    for(int p=1;p<=71;p++) begin
      if((p & (p-1))!=0) begin
        if(n==b) return 8'h80 | 8'(p);
        n++;
      end
    end
    return 'x;
  endfunction
  task automatic check_word(input int i,input logic [143:0] mask,input logic [15:0] expected);
    logic [143:0] value;
    value=sample(i);
    @(negedge clk);
    index=12'(i);wr=0;rd=1;inject=mask;
    @(posedge clk);#3;
    if({valid,conflict,double_e,single_e}!=={3'b100,|mask} || result!==value[127:0])
      $fatal(1,"Data mismatch row=%0d mask=%h got=%h expected=%h flags=%b",i,mask,result,value[127:0],{valid,conflict,double_e,single_e});
    if(syndrome!==expected)
      $fatal(1,"Syndrome mismatch row=%0d mask=%h got=%h expected=%h",i,mask,syndrome,expected);
  endtask
`endif
  initial begin
    index='0;inject='0;payload='0;flip=$test$plusargs("FLIP_WRITE");
    repeat(4) @(negedge clk);
    rst_n=1;
`ifdef KERNEL
    for(int i=0;i<2048;i++) begin
      @(negedge clk); wr=1;index=12'(i);payload=sample(i)^144'(flip && i==0);
    end
    for(int i=0;i<2048;i++) begin
      @(negedge clk); wr=0;rd=1;index=12'(i);
      @(posedge clk);#3;
      if(word!==sample(i)) $fatal(1,"Data mismatch row=%0d word=%h",i,word);
    end
    $display("KERNEL_PASS words=2048 bits=294912");
`else
    for(int i=0;i<4096;i++) begin
      @(negedge clk); wr=1;index=12'(i);payload=sample(i)^144'(flip && i==0);
    end
    for(int i=0;i<4096;i++) check_word(i,'0,'0);
    for(int b=0;b<144;b++)
      check_word((b*127)%4096,144'b1<<b,16'(error_code(b%72))<<((b/72)*8));
    $display("LMEM_PASS words=4096 bits=524288 secded=144");
`endif
    $finish;
  end
endmodule
