module model_driver;
 bit clk;
 bit rst_n;
 always #5 clk=~clk;
 initial begin repeat(5) @(negedge clk); rst_n=1; end
 tb_llm_inference_cluster bench(clk,rst_n);
endmodule
