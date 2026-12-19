# Engineering Documentation, Silicon Signoff & Literature Audits (`docs/`)

| Document | Scope & Verified Contents |
| :--- | :--- |
| [`GROQ_LPU_ARCHITECTURE_SPEC.md`](GROQ_LPU_ARCHITECTURE_SPEC.md) | Complete microarchitectural specification: 8-slice spatial superlane topology, 20-field `144-bit` VLIW ISA (`groq_vliw_instr_t`), 44-bank SRAM + `Hamming(72,64)` SECDED, `RealSync` deskew & 256-LPX Dragonfly fabric |
| [`COMMERCIAL_READINESS_AUDIT.md`](COMMERCIAL_READINESS_AUDIT.md) | Commercial tapeout-grade RTL & SoC hardening report (v1.0 & v2.0): APB3 CSR+WDT+PMU, Dual-Clock Async AXI4-Stream CDC, Bank-Level DMA/KV-Compute Overlap, unified LPX engines, 20/20 Formality LEC, 15/15 Formal SAT, OpenROAD 45nm/130nm closure & foundry boundary |
| [`COMMERCIAL_32K_7B_CHIP_EVAL.md`](COMMERCIAL_32K_7B_CHIP_EVAL.md) | Commercial chip-level ultra-long context (`16K–32K`) & large-model (`Qwen2.5-1.5B/3B/7B`) evaluation: `FWHT-16` + Outlier Auto-Promote (`CSR=131`), 2-pass `32K` VCS Split-KV FlashAttention, `120/120` NIAH, real `0.5B→7B` VCS Speculative Decoding (`3.609 tok/step`), & `4,367.5×` Continuous Batching SLA |
| [`LLM_OPERATOR_BENCHMARKS.md`](LLM_OPERATOR_BENCHMARKS.md) | 14-operator modern LLM RTL benchmark suite on Synopsys VCS (`Prefill B=8`, `GQA FlashAttention`, `MoE Top-2`, `LayerNorm+GeGLU`, `SXM Transpose`, `8-Chip AllReduce/AllGather`, 6-format `MXFP8/NVFP4`, `KV Quant`, `EAGLE-2 Sampler`) |
| [`LONG_CONTEXT_AND_LARGE_MODEL_EVAL.md`](LONG_CONTEXT_AND_LARGE_MODEL_EVAL.md) | Multi-scale evaluation (`Stories260K` → `Qwen2.5-1.5B`, `L=128–8,192`), 8-chip VCS Split-KV (`1.083 cyc/KV-tok`), 3 real KV-quant RTL bugs fixed, & weight-paged overlay scaling |
| [`GROQ_PPA_AND_GAP_ANALYSIS.md`](GROQ_PPA_AND_GAP_ANALYSIS.md) | Synopsys DC + Formality LEC + OpenROAD 2.0 PPA analysis (IHP SG13G2 130nm + Nangate45 45nm, hard SRAM macros, pipelined VXM/HeadReduce) & itemized gap decomposition vs. official Groq TSP/LPX silicon |
| [`GROQ_ARCH_GAP_AUDIT.md`](GROQ_ARCH_GAP_AUDIT.md) | Line-by-line microarchitectural gap audit comparing RTL slices, deterministic execution, and interconnect against official ISCA/ASPLOS papers and US patents |
| [`cluster_retirement.md`](cluster_retirement.md) | 8-chip Dragonfly cluster retirement protocol, credit accounting, and autonomous causal block verification notes |
| [`pcs_and_switch_review.md`](pcs_and_switch_review.md) | 64B/66B C2C SerDes PCS framing, CRC-16, Go-Back-N replay window, and elastic switch design review |
| [`LITERATURE_115_SOURCES_MASTER_AUDIT.md`](LITERATURE_115_SOURCES_MASTER_AUDIT.md) | Master 115-source (`[S01]`–`[S115]`) cross-verification against ISCA 2020/2022, ASPLOS 2023, 24 US Patents & NVIDIA GTC 2026 disclosures |
| [`LITERATURE_60_SOURCES_AUDIT_AND_CROSS_VERIFICATION.md`](LITERATURE_60_SOURCES_AUDIT_AND_CROSS_VERIFICATION.md) | Wave-1 60-source architectural & RTL traceability audit |
