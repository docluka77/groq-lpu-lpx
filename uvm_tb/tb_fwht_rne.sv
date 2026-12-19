// The exact DC coefficient is (a+b)/4.  b spans both sides of a half ULP.
module tb_fwht_rne;
  bit clk, rst_n, valid, bypass;
  logic [255:0] x, y;
  logic v, special;
  always #5 clk = !clk;
  groq_fwht16_bf16_rotator dut(
    .clk(clk), .rst_n(rst_n), .valid_i(valid), .bypass_i(bypass),
    .bf16_in_lo_i(x[127:0]), .bf16_in_hi_i(x[255:128]), .valid_o(v),
    .bf16_out_lo_o(y[127:0]), .bf16_out_hi_o(y[255:128]),
    .nan_inf_bypass_o(special), .in_emax_o());
  task automatic check(input logic [15:0] a,b,want);
    @(negedge clk); x='0; x[15:0]=a; x[31:16]=b; valid=1;
    @(negedge clk); valid=0; x='0;
    @(negedge clk);
    if (v !== 1 || special !== 0) $fatal(1,"valid or special");
    for (int i=0; i<16; i+=2)
      if (y[i*16+:16] !== want) $fatal(1,"RNE a=%h b=%h lane=%0d got=%h want=%h",a,b,i,y[i*16+:16],want);
  endtask
  // Generate with python3 uvm_tb/test_fwht_reference.py vectors.txt,
  // then run the test with +VECTORS=vectors.txt.
  string vector_file;
  int fd, n, flag, fields;
  logic [255:0] input_word, expected;
  initial begin
    repeat(2) @(negedge clk); rst_n=1;
    check('h3f80,'h3b80,'h3e80); // 1 + 1/256, even tie
    check('h3f81,'h3b80,'h3e82); // odd tie
    check('hbf80,'hbb80,'hbe80);
    check('h3f80,'h3b60,'h3e80); // below
    check('h3f80,'h3b90,'h3e81); // above
    check('h3fff,'h3b80,'h3f00); // carry into exponent
    if ($value$plusargs("VECTORS=%s", vector_file)) begin
      fd = $fopen(vector_file,"r");
      if (!fd) $fatal(1,"cannot open %s",vector_file);
      n=0;
      while (!$feof(fd)) begin
        fields=$fscanf(fd,"%h %h %d",input_word,expected,flag);
        if (fields==-1) break;
        if (fields!=3) $fatal(1,"bad vector %0d",n);
        @(negedge clk); x=input_word; valid=1;
        @(negedge clk); valid=0; x='0;
        @(negedge clk);
        if (v!==1 || special!==flag[0] || y!==expected)
          $fatal(1,"block=%0d x=%h y=%h want=%h special=%b",n,input_word,y,expected,special);
        n++;
      end
      $fclose(fd);
      if (n!=2037) $fatal(1,"incomplete reference set %0d",n);
      $display("FWHT_DENSE_PASS words=%0d",16*n);
    end
    $display("FWHT_RNE_PASS"); $finish;
  end
endmodule
