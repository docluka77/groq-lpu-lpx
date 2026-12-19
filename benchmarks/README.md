# Multi-Chip RTL, Commercial LLM & Rack-Scale Benchmarks (`benchmarks/`)

Contains directly measured Synopsys VCS RTL datasets, real multi-scale LLM evaluation outputs (`Stories260K` → `Qwen2.5-7B` up to `L = 32,768`), and clearly separated rack-scale architectural models.

## Directly Measured Commercial RTL & Real-Checkpoint Datasets

| Dataset / Doc | Scope & Tooling | Key Measured Highlights |
| :--- | :--- | :--- |
| [`commercial_32k_7b_measured.json`](commercial_32k_7b_measured.json) | `Qwen2.5-1.5B/3B/7B` up to `L = 32,768` (Tesla V100S-32GB + 8-Chip VCS + 45nm OpenROAD) | `32K` 2-pass VCS FlashAttention (`34,898` cyc, `1.065 cyc/tok`); `3B`/`7B` full-K overlays (`38.15`/`47.11 dB`); **`120/120` NIAH**; real `0.5B→7B` VCS SpecDecode (`3.609 tok/step`, `64/64` exact); `4,367.5×` TTFT P99 SLA |
| [`longctx_largemodel_measured.json`](longctx_largemodel_measured.json) | `Stories260K` → `Qwen2.5-1.5B`, `L = 128–8,192` (8-Chip VCS + V100S-32GB) | 9/9 VCS Split-KV (`1.083 cyc/tok` @ `8K`); 4/4 VCS real checkpoint Layer-0 GEMM (`211.5 GOPS @ 332 MHz`); `150/150` 8K NIAH on Tier-1 modes |
| [`llm_ops_measured.json`](llm_ops_measured.json) | 14 Modern LLM Operators on Synopsys VCS (`llm_ops_cluster` + `llm_accel_engines`) | `276.8 GOPS` Prefill B=8 (`3.20×` vs B=1), `28`-cycle 8-Chip AllReduce (`84.3 ns`), 6-format `MXFP8/NVFP4` Pareto frontier (`42.6 → 18.9 dB`), `92.71%` URG coverage |
| [`llm_inference_rtl/VCS_WORKLOADS.md`](llm_inference_rtl/VCS_WORKLOADS.md) | Cycle-accurate VCS workloads & reproduction pointers | Maps Stories260K, Qwen2.5, and Dragonfly cluster suites to exact VCS commands |

## Cluster RTL, Disaggregated Prefill-Decode & Architectural Rack Subdirectories

| Subdirectory | Workload & Hardware Scope | Key Result |
| :--- | :--- | :--- |
| [`llm_inference_rtl/`](llm_inference_rtl/) | 2-Chip `RealSync` LPU Cluster (`groq_lpu_cluster_top`) Decode | `272` cycles, `21` tensors bit-exact (`0` bit errors), `0` `RealSync` skew/CRC faults |
| [`deepseek_mla_moe_8chip/`](deepseek_mla_moe_8chip/) | DeepSeek-V3/R1 MLA + MoE on 8-Chip Dragonfly RTL Cluster | `100%` bit-exact vs. Python golden across 8-chip Radix-2 XOR butterfly `AllReduce` |
| [`disagg_prefill_decode_8chip/`](disagg_prefill_decode_8chip/) | Prefill → NVLink-C2C KV Quantizer → 8-Chip LPX Decode + EAGLE-2 | `100%` bit-exact closed-loop RTL execution |
| [`lpx_rack_and_spec_decode/`](lpx_rack_and_spec_decode/) | *Architectural Projection*: 256-Chip 4nm LPX MGX Rack (`Llama-3.1 405B` & `DeepSeek-V3 671B`) | Modeled rack-scale energy & throughput projections (distinct from measured 45nm silicon) |
| [`rtl_perf_energy_calibration/`](rtl_perf_energy_calibration/) | 10,000-Cycle Full-RTL Hardware-in-the-Loop Calibration (`BM-01`–`BM-18`) | `18/18` benchmarks calibrated within `<= 0.96%` max relative error (`98.56%` MXM utilization) |
