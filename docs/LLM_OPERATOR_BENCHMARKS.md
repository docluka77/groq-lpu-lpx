# Groq LPU / TSP / LPX — Modern LLM Operator RTL Benchmark Suite (14 Operators)

> **Methodology**: Every number below is measured directly on cycle-accurate SystemVerilog RTL using **Synopsys VCS `X-2025.06-SP1` + UVM 1.2 + URG** and **Yosys `0.53+81` + `slang` Formal SAT** on `rgsver` (`node02`), driven by **real `stories260K.bin` weights, intermediate hidden states, KV-Cache tensors, and vocab logits** verified against independent **PyTorch FP32** references. Clock-based throughput conversions use our measured **45nm Nangate45 post-route core clock (`332.0 MHz`)**.

---

## 1. Three Real RTL Numerical Defects Caught & Fixed by Real LLM Operator Testing

Running genuine Stories260K weights against PyTorch FP32 immediately exposed **3 subtle hardware arithmetic bugs** that previous synthetic unit/smoke tests and sign-symmetry formal checks missed:

| # | RTL Module | Root Cause Caught by Real LLM Tensors | Engineering Fix Applied | Measured Accuracy Impact (vs. PyTorch FP32) | Formal Proof Re-Verification |
| :-: | :--- | :--- | :--- | :--- | :---: |
| **1** | `rtl/groq_mxfp8_nvfp4_dot_engine.sv` | `MODE_MXFP8_E4M3` compressed exponent sum by 1/2 (`floor((a_ee4+w_ee4)/2)`) and `MODE_MXFP8_E5M2` by 1/4, collapsing `2.0 × 1.0` and `1.0 × 1.0` to identical products. | Replaced with exact Q10 fixed-point shift alignment (`1.0 × 1.0 → 64 << 4 = 1024`, overflow-free 24-bit per lane, full subnormal support). | `MXFP8_E4M3`: **`0.999477`** cosine (**`29.79 dB`** SQNR); `MXFP8_E5M2`: **`0.998360`** (**`24.28 dB`**). | **PASS** (6-step Yosys `slang` SAT, 0 err) |
| **2** | `rtl/groq_mxfp8_nvfp4_dot_engine.sv` | Line 247 `$signed({1'b0, act_m4 * wt_m4})` performed self-determined **4-bit multiplication** inside concatenation (`8 × 8 = 64` truncated to `4'h0`, zeroing entire blocks!). | Widened explicitly to 8-bit unsigned product `scale_m8 = {4'd0, act_m4} * {4'd0, wt_m4}` before `>>> 6`. | `NVFP4_E4M3_SCALE`: cosine jumped **`0.8470 → 0.994412`** (**`19.43 dB`** SQNR, beating E8M0 by **`+0.52 dB`**!). | **PASS** (6-step Yosys `slang` SAT, 0 err) |
| **3** | `rtl/groq_c2c_kv_quant_rx_engine.sv` | `QUANT_BF16_TO_NVFP4_E2M1` set `scale_e8m0 = e_max - 2` and clamped at `rel_exp >= 3`, leaving the top `e2=3` (`4.0/6.0`) bin unused and flushing values `< 0.25 × max` to zero (3× range instead of 12×). | Upgraded to `scale_e8m0 = e_max - 3` with full 4-exponent E2M1 range (`0.5, 1.0, 1.5, 2.0, 3.0, 4.0, 6.0`, including exact `0.5` subnormal). | `BF16 → NVFP4` (4× KV compression): KV cosine jumped **`0.9021 → 0.989185`**, reconstructed **Attention Score cosine = `0.991556`**! | **PASS** (4-step Yosys `slang` SAT, 0 err) |

---

## 2. Suite A — 8-Chip Full 144-bit VLIW Cluster Operator Benchmarks (`uvm_tb/vcs/llm_ops_cluster`)

All **7/7** programs compiled via `compiler/groq_llm_ops.py` & `compiler/groq_model_compiler.py` (with zero hardwired decode FSMs, `.gasm` assembler roundtrip verification, and cycle-/bit-exact readback checks across all 8 chips / 64 slices on Synopsys VCS):

| # | Operator (VCS Seed) | LLM Workload Mapping | Total Cycles | Cycles / Token | Compressed IMEM Depth | HW Loops / Comp. Ratio | Measured Performance (@ 45nm `332.0 MHz`) | Verdict |
| :-: | :--- | :--- | :---: | :---: | :---: | :---: | :--- | :---: |
| **1A** | `prefill_gemm_b8` (`9701`) | Llama/Stories Prefill Batch=8 (`QKV+O+FFN`, Dual-MXM `II=1`, `327,680` INT8 ops) | **393** | **49.12** | 335 | 32 loops / `2.35×` | **`276.82 GOPS`** (**3.20×** vs. B=1 Decode; `1,920` C2C tx, `0` conflicts) | **PASS** |
| **1B** | `decode_gemm_b1` (`9707`) | Single-Token Decode Baseline (`B=1`, identical weights, `40,960` INT8 ops) | **157** | **157.00** | 113 | 32 loops / `2.83×` | **`86.62 GOPS`** (weight-load dominated baseline) | **PASS** |
| **2** | `gqa_flash_attn_16tok` (`9702`) | Llama-3 / Qwen2.5 **GQA (2:1)** + **16-Token Flash-Style Tiled Online Softmax** (4 tiles × 4 tok) | **1,144** | 572.0 / head | 600 | 0 / **`33.37×`** | Dual Q-heads in lockstep sharing 16-tok KV SRAM (`MAX_ELEM` + `EXP_LUT` online rescale) | **PASS** |
| **3** | `moe_top2_ffn` (`9703`) | Mixtral / DeepSeek-V3 **MoE Top-2 Router Softmax + 8-Chip Parallel Dual-Expert SwiGLU** | **207** | **207.0** | **77** | **34 loops** / `24.53×` | `0.623 µs` / token (`Chips 0..3 = Expert A || Chips 4..7 = Expert B` + gated merge) | **PASS** |
| **4** | `layernorm_geglu_block` (`9704`) | Gemma-2 / GPT / BERT **Full Hardware LayerNorm** (Mean/Sub/Var/RSQRT/Affine) + **GeGLU (`VXM_GELU_LUT`)** | **233** | **233.0** | **95** | **18 loops** / `24.13×` | `0.702 µs` / token (exact `/16` RNE mean + `GELU_LUT` + zero-cycle `SWAP_W` Down + Residual) | **PASS** |
| **5** | `sxm_transpose_kt_attn` (`9705`) | **SXM 16×16 Hardware Matrix Transpose** ($K \to K^T$, zero SRAM round-trip) → `MXM_W` `4×16` Attn Score | **133** | **33.25 / query** | **36** | 2 loops / **`36.69×`** | `0.401 µs` for 16×16 transpose + `4×16` systolic score matrix (`16×` compute density vs. VXM dot) | **PASS** |
| **6** | `collective_8chip` (`9706`) | **8-Chip Dragonfly Collectives**: 3-Stage Tree `AllReduce-Sum` + 8-Chip Collision-Free `AllGather` | **92** *(AR: 28)* | — | **18** | 0 / `22.56×` | **AllReduce = `28` cycles (`84.34 ns`)**; **AllGather wave = `42.50 GB/s`** (`0` collisions) | **PASS** |

*URG Code Coverage (`llm_ops_cluster`, 7 tests)*: Line `40.18%` | Cond `41.15%` | Toggle `25.86%` | Branch `27.73%` (across the full 8-chip 64-slice cluster including unexercised fault-injection/replay branches).

---

## 3. Suite B — Groq 3 LPX Multi-Precision & Specialized LLM Engine Benchmarks (`uvm_tb/vcs/llm_accel_engines`)

All **4 tracks / 8 specialized operator engines** executed on VCS (`9801 PASS`) with **URG Coverage: Line `92.44%` | Cond `91.78%` | Toggle `92.43%` | Branch `94.20%` (Module Score `92.71%`)**.

### 3.1 `groq_mxm_slice` Multi-Precision 16×16 Systolic GEMM (48 Real Stories260K Tiles + Zero-Skip Gating)

| Precision Mode | Samples | Cosine Sim (vs. FP32) | SQNR (dB) | MAE | Zero-Skip Gate Rate (Dense) | Zero-Skip Gate Rate (ReLU-Sparse) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **`W16A16_Q88`** (`PREC_FP16`) | 48 | **`1.000000`** | **`85.53 dB`** | `0.000016` | 0.00% | **`62.50%`** |
| **`INT8`** (`PREC_INT8`) | 48 | **`0.999974`** | **`42.77 dB`** | `0.003360` | 0.00% | **`64.06%`** |
| **`FP8_E4M3`** (`PREC_FP8_E4M3`) | 48 | **`0.999693`** | **`31.97 dB`** | `0.010771` | 0.00% | **`64.06%`** |

### 3.2 `groq_mxfp8_nvfp4_dot_engine` — Complete 6-Format Microscaling Pareto Frontier (128 Real 32-Dim LLM Blocks)

| Hardware Format (`mode_i`) | Beats / 32-Dim | Compute Density | Cosine Sim (vs. FP32) | SQNR (dB) | MAE | HW Zero-Skip Rate | Key Engineering Insight |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :--- |
| **`INT8_SYM`** (`0`) | 2 | `1.0×` | **`0.999975`** | **`42.62 dB`** | `0.006955` | 1.59% | Near-lossless integer reference |
| **`MXFP8_E4M3`** (`1`) | 2 | `1.0×` | **`0.999477`** | **`29.79 dB`** | `0.028184` | 0.00% | OCP MXFP8 high-mantissa default (DeepSeek-V3 / Blackwell) |
| **`MXFP8_E5M2`** (`2`) | 2 | `1.0×` | **`0.998360`** | **`24.28 dB`** | `0.057279` | 0.00% | Wide dynamic range for outlier channels / gradients |
| **`W4A8_MIXED`** (`4`) | 2 | `1.0×` *(2× wt BW)* | **`0.997725`** | **`23.24 dB`** | `0.068227` | `9.50%` | Memory-bound decode sweet spot (50% weight SRAM savings!) |
| **`NVFP4_E4M3_SCALE`** (`5`) | **1** | **`2.0×`** | **`0.994412`** | **`19.43 dB`** | `0.096326` | `15.58%` | **2× throughput + `+0.52 dB` SQNR over E8M0** via fractional E4M3 scales |
| **`NVFP4_E2M1` (E8M0)** (`3`) | **1** | **`2.0×`** | **`0.993585`** | **`18.91 dB`** | `0.108205` | `19.85%` | 2× peak throughput with power-of-two E8M0 scales |

*Edge guards verified in VCS*: Block-scale zero gate (`act_scale=0x00` → `unaccum_dot=0`, `32` skipped sub-lanes) & E4M3 NaN (`0x7F` → canonical IEEE QNaN `0x7FC0_0000`).

### 3.3 `groq_c2c_kv_quant_rx_engine` — Disaggregated Prefill→Decode On-the-Fly KV-Cache Compression

| Compression Mode | KV Vectors (16-Lane) | Memory Savings | Reconstructed KV Cosine Sim | KV SQNR (dB) | End-to-End Attention Score ($Q\cdot K^T$) Cosine Sim |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **`BF16 → MXFP8_E4M3`** (`0`) | 32 (16 K + 16 V) | **`2×`** | **`0.999667`** | **`24.94 dB`** | **`0.999608`** |
| **`FP16 → MXFP8_E4M3`** (`1`) | 32 (16 K + 16 V) | **`2×`** | **`0.999667`** | **`24.94 dB`** | **`0.999608`** |
| **`BF16 → NVFP4_E2M1`** (`2`) | 32 (16 K + 16 V) | **`4×`** | **`0.989185`** | **`14.08 dB`** | **`0.991556`** |

*Edge guard verified*: BF16 Inf/NaN (`0x7F80`) deterministically sets `nan_inf_clamped_o=1` and saturates to max finite E4M3 (`0x77`).

### 3.4 `groq_spec_decode_tree_sampler` — Bitonic Sorting, Nucleus Sampling & 8-Node Speculative Tree Verification

- **10-Layer 16-Lane Bitonic Sorting Network**: 100% strict descending monotonicity verified across all 40 real Stories260K Top-16 logit vectors (`0` violations).
- **Greedy Argmax**: **`100.0%`** exact Top-1 token match across 20 real generation steps.
- **Top-K (`K=4`) + Top-P Nucleus Sampling**: **`100.0%`** valid nucleus mask enforcement & token selection across 20 steps.
- **8-Node Medusa / EAGLE-2 Speculative Draft Tree Verifier** (32 trees, 100% bit-exact match vs. independent Python causal-ancestor oracle, `kv_ring_advance_o == accepted_draft_len_o`):

| Speculative Tree Scenario | Measured Avg Emitted Tokens / Step (incl. Bonus) | Effective Decode Speedup (vs. 1 tok/step) |
| :--- | :---: | :---: |
| **`HIGH_ACCEPT_90`** (~90% draft match) | **`4.88 tok/step`** | **`4.88×`** |
| **`MED_ACCEPT_65`** (~65% draft match) | **`4.62 tok/step`** | **`4.62×`** |
| **`LOW_ACCEPT_25`** (~25% draft match) | **`2.38 tok/step`** | **`2.38×`** |
| **`REJECT_FALLBACK`** (all draft rejected) | **`2.00 tok/step`** *(root + bonus, deadlock-free)* | **`2.00×`** |
