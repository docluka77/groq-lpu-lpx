# Deterministic 144-Bit VLIW Spatial Compiler & Assembler Stack (`compiler/`)

Implements Groq's **Software-Scheduled Network & Deterministic 144-Bit VLIW Compiler**, `.gasm` text assembler/disassembler, full-Transformer multi-chip compiler, 2-slot nested hardware-loop compressor, and RTL co-simulation harnesses.

| File | Description |
| :--- | :--- |
| [`groq_deterministic_compiler.py`](groq_deterministic_compiler.py) | Core deterministic 144-bit VLIW bundle emitter, static Software Aligned Counter (`SAC`) flight-delay scheduler, stream collision checker, and `NOP_DELAY` RLE compressor |
| [`groq_assembler.py`](groq_assembler.py) | Bidirectional `.gasm` human-readable assembly parser, mnemonic encoder, disassembler, and 100% bit-exact roundtrip verifier for all 8 slices |
| [`groq_model_compiler.py`](groq_model_compiler.py) | Full 8-chip Transformer Decoder Layer compiler (`Pre-RMSNorm → QKV + Tree AllReduce → RoPE → KV Append → Causal Attention → SWAP_W O-Proj → Post-RMSNorm + SwiGLU FFN`) & weight-paged multi-overlay generator (`Qwen2.5-3B/7B` full-K verified on VCS) |
| [`groq_llm_ops.py`](groq_llm_ops.py) | Modern LLM operator VLIW generators (`Prefill B=8`, `Decode B=1`, `GQA FlashAttention`, `MoE Top-2`, `LayerNorm + GeGLU`, `SXM 16×16 Transpose + MXM`, `8-Chip AllReduce / AllGather`) |
| [`groq_longctx_compiler.py`](groq_longctx_compiler.py) | Ultra-long context (`L = 128–32,768`) 8-chip Split-KV Systolic FlashAttention compiler with 2-slot nested HW loops (`96.85×` IMEM compression, `1.062–1.065 cyc/KV-tok`, Dual-Bank `16K` resident & 2-pass `32K` online-softmax merge) |
| [`tb_compiler_rtl_cosim.sv`](tb_compiler_rtl_cosim.sv) | SystemVerilog RTL co-simulation testbench executing compiler-emitted 144-bit VLIW programs on `groq_lpu_top` |
| [`sim_compiler_cosim.cpp`](sim_compiler_cosim.cpp) | Verilator C++ driver for compiler-to-RTL cycle-accurate verification |
| [`test_compiler_and_rtl_cosim.py`](test_compiler_and_rtl_cosim.py) | Automated compiler test suite verifying zero stream collisions and 100% bit-exact RTL vs. Golden Model match |
