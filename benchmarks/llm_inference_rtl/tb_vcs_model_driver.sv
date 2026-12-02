module model_driver;
 bit clk;
 bit rst_n;
 always #5 clk=~clk;
 initial begin repeat(5) @(negedge clk); rst_n=1; end
`ifdef GROQ_DIGITS
 tb_llm_inference_cluster #(.MAX_IMEM_PC(500)) bench(clk,rst_n);
 always @(negedge clk) if (bench.icu_enable_q) begin
   if (bench.c0_valid_east[5][1]) $display("GROQ_IMAGE 0 %032x",bench.c0_data_east[5][1]);
   if (bench.c1_valid_east[5][1]) $display("GROQ_IMAGE 1 %032x",bench.c1_data_east[5][1]);
 end
`else
 tb_llm_inference_cluster bench(clk,rst_n);
`endif
endmodule
