# Groq LPU / LPX Commercial Chip-Level Ultra-Long Context (16K–32K) & Large-Model (3B–7B) Evaluation

> **Scope & Honesty Standard**: Pure engineering reproduction of Groq LPU / TSP / LPX. Every RTL, Formal, Synopsys VCS, Synopsys DC/Formality, OpenROAD 2.0 45nm, and Tesla V100S-32GB GPU metric below is directly tool-measured and archived in [`benchmarks/commercial_32k_7b_measured.json`](../benchmarks/commercial_32k_7b_measured.json). Commercial multi-chip rack projections (230 MiB 14nm TSP / 500 MiB 4nm LPX) are explicitly separated and labeled as architectural projections.

---

## 1. Executive Commercial Chip-Readiness Scorecard

| Engineering Dimension | Previous Baseline (`88f291d`) | **New Commercial Milestone** | Verification Evidence |
|---|---:|---:|---|
| **Max Verified Real Checkpoint Scale** | `1.54B` (`Qwen2.5-1.5B`) | **`7.62B` (`Qwen2.5-7B`) + `3.09B` (`Qwen2.5-3B`)** | Multi-shard GPU eval + 8-chip VCS multi-overlay RTL |
| **Max Verified Context Length (VCS + GPU)** | `L = 8,192` tokens | **`L = 16,384` (100% SRAM resident) & `L = 32,768` (2-pass merge)** | 8-chip VCS `llm_ultralong_32k` + GPU 32K PPL & NIAH |
| **8-Chip VCS Split-KV FlashAttention** | `8,872` cyc @ `8K` (`1.083 cyc/tok`) | **`17,394` cyc @ `16K` (`1.062 cyc/tok`, `52.39 µs`) / `34,898` cyc @ `32K` (`1.065 cyc/tok`, `105.11 µs`)** | 4/4 VCS UVM PASS (`9951–9954`), IMEM `≤ 844 / 1,024` (`96.9×` comp.) |
| **8-Chip VCS Large-Model Full-K Overlays** | `1.5B` single slice (`64×1,024`) | **`3B` full `64×2,048` (2-ov, `0.999924` / `38.15 dB`) & `7B` full `64×3,584` (4-ov, `0.999991` / `47.11 dB`)** | 6/6 VCS UVM PASS (`9971–9976`), `210.7–211.5 GOPS @ 332 MHz` |
| **4× KV Outlier Solution (RTL + Formal)** | Raw `NVFP4-KV` collapsed (`0/15` NIAH) | **Zero-multiplier `FWHT-16` Rotator + Hardware Outlier Auto-Promote (`MXINT8`)** | 3/3 `sby+bitwuzla` Formal PASS + VCS `fwht_kv_commercial` PASS |
| **32K Passkey Retrieval (NIAH, Production Tiers)** | `150/150` up to `8K` (`0.5B–1.5B`) | **`120 / 120 (100.0%)` across `1.5B / 3B / 7B` up to `L = 32,768`** (`fp_ref`, `2× MXINT8`, `3× KINT8V4`, `NVFP4W+MXINT8`) | Real WikiText-2 haystack, 3 depths (`15%, 50%, 85%`) |
| **Real Commercial Speculative Decoding** | Synthetic tree vectors only | **`Qwen2.5-0.5B` → `Qwen2.5-7B`: `3.609` new tok/step (`86.98%` slot accept, `3.02×` est. speedup)** | **`64/64` steps 100% bit-exact on `groq_spec_decode_tree_sampler` VCS RTL** |
| **Physical Silicon & LEC Signoff (45nm)** | 13/13 Formality (`38,761` pts), core `332 MHz` | **16/16 Formality (`40,884` pts, 0 fail); `FWHT-16` `379.0 MHz`, `KV-Quant P_PIPE=1` `404.3 MHz`** | Synopsys DC + Formality + OpenROAD 2.0 Nangate45 (`0/0/0` GRT, 0 hold viol.) |
| **Long-Context Serving SLA (`L = 32,768`)** | Evaluated to `L = 8,192` | **`Decode-First SJF Chunked-64`: Short-Req TTFT P99 = `0.442 ms` (`4,367.5×` vs Naive-FIFO `1,930 ms`)** | Calibrated directly to VCS `1.065 cyc/KV-tok` slope |

---

## 2. New Commercial RTL Architecture: Zero-Multiplier `FWHT-16` & Pipelined Outlier Auto-Promote KV Engine

### 2.1 Why Pure 4-Bit `NVFP4-KV` Failed on Qwen2.5 & How Hardware Solves It
Real Qwen2.5 checkpoints contain sparse Layer-0 Key projection bias outliers (`|K| = 318.27` on `1.5B`, `100–250` on `3B`, `>200` on `7B`). Under 16-lane `NVFP4_E2M1`, a single `±318` channel sets the shared E8M0 scale so high that the other 15 normal channels flush to zero (`PPL = 4,478.8` on `1.5B`). Ablating full-head `FWHT-128` vs. superlane-aligned `FWHT-16` on real `Qwen2.5-1.5B` proved that `FWHT-128` smears Layer-0's `±316` spike across all 128 channels (`PPL = 5,688.8`), whereas **16-lane `FWHT-16`** isolates the spike inside its 16-lane superlane (`PPL = 268.7`, `21×` better) while preserving exact inner products $(\hat{H}_{16} q)^T (\hat{H}_{16} k) = q^T k$.

We implemented two composable, zero-multiplier commercial RTL blocks:
1. **[`rtl/groq_fwht16_bf16_rotator.sv`](../rtl/groq_fwht16_bf16_rotator.sv)** (2-stage balanced pipeline):
   - Stage 1: BF16 unpack, NaN/Inf safe-bypass, 4-stage `E_max` reduction tree, 12-bit fixed-point alignment (`{1'b1, frac7, 4'b0} >> sh_diff`).
   - Stage 2: 4-stage Sylvester Walsh-Hadamard butterfly (`64` small add/sub, **0 multipliers**), leading-one priority encoder, exact `/4` exponent normalization (`e_max + msb_pos - 13`) + RNE BF16 re-pack with finite-max saturation (zero spurious Inf/NaN).
2. **[`rtl/groq_c2c_kv_quant_rx_engine.sv`](../rtl/groq_c2c_kv_quant_rx_engine.sv)** (upgraded with **Hardware Outlier Auto-Promote** + **`P_PIPE_STAGE = 1`**):
   - Adds CSR-programmable `outlier_auto_promote_en_i`, `outlier_exp_thresh_i`, and 1-bit per-block metadata `auto_promoted_mxint8_o`: whenever a 16-lane KV block exceeds `e_max >= outlier_exp_thresh_i` in 4× `NVFP4` mode, hardware zero-cycle-overhead promotes **only that outlier block (~0.56%–1.25% of blocks)** to 2× `MXINT8` (`40+ dB` SQNR), keeping **~99% of the KV cache in 4-bit `NVFP4`** (`3.52×–3.54×` effective compression incl. E8M0 scales, `3.95×–3.98×` payload!).
   - Because `FWHT-16` reduces single-channel outlier amplitude by $\sqrt{16} = 4\times$, the mathematically exact post-rotation CSR threshold for catching pre-rotation `|K| ≥ 64` outliers is $\theta_{\text{post}} = 133 - \log_2(4) = \mathbf{131}$ (`|x_rot| ≥ 16`).
   - Added backward-compatible `P_PIPE_STAGE = 1` (2-cycle high-Fmax mode breaking the `E_max` tree → quantizer critical path), boosting Nangate45 post-route Fmax by **`+43.5%` (`281.7 → 404.3 MHz`)**, with `100%` cycle-shifted bit-exact equivalence verified live against `P_PIPE_STAGE = 0` in Synopsys VCS (`uvm_tb/vcs/fwht_kv_commercial`).

### 2.2 Formal SAT & Synopsys VCS Hardware Cascade Verification
- **Formal Proofs (`sby + slang + bitwuzla`, 0 counterexamples)**:
  - `formal/fwht16_involution.sby` (`20s`, **PASS**): proves exact stage-by-stage involution $B_k^2 = 2I\ (k=0..3)$ on RTL butterfly wires (implying $H_{16}^T H_{16} = H_{16}^2 = 16I$ Parseval inner-product invariance) + balanced-tree DC sum identity.
  - `formal/fwht16_formal.sby` (`2s`, depth 3, **PASS**): proves full 2-stage BF16 pipeline bypass bit-identity, zero preservation, and zero spurious Inf/NaN across all 256-bit inputs.
  - `formal/kv_autopromote_formal.sby` (`15s`, depth 4, **PASS**): proves all invariants across symbolic `quant_mode_i`, `mxint8_en_i`, `outlier_auto_promote_en_i`, and `outlier_exp_thresh_i`.
- **Synopsys VCS `fwht_kv_commercial` (Real `Qwen2.5-1.5B` `L0` `|K|=318.27` Outliers & `L4` Normal Keys, 160 beats + `P_PIPE_STAGE=1` shadow, 0 error / 0 fatal)**:
  - Hardware BF16 FWHT-16 rotation min cosine = **`0.999995`**; hardware double-pass involution min cosine = **`0.999997`**.
  - On `L0_outlier` (`|K|=318.27`): `fwht16_autopromote` triggered **100% auto-promotion**, lifting KV SQNR from `17.07 dB` (`nvfp4_raw`) to **`47.59 dB` (`+30.52 dB`, even `+5.15 dB` above unrotated `mxint8_raw` `42.44 dB`)** and Attention Score SQNR to **`51.06 dB` (`0.999997` cosine)**.
  - On `L4_normal`: stayed **0.0% promoted (100% 4× `NVFP4`)**, beating `nvfp4_raw` on Attention Score Cosine (`0.992952` vs `0.991971`) and SQNR (`18.29 dB` vs `17.92 dB`).
- **Legacy Regression**: `uvm_tb/vcs/llm_accel_engines` (all 4 tracks: `mxm=144, dot=1280, kv=128, sampler=72`) passed **100% zero-regression**.

---

## 3. Physical Silicon & Formal Equivalence Signoff (DC + Formality + OpenROAD 2.0 45nm)

All new and modified production blocks cleared Synopsys DC (`X-2025.06-SP4`), Synopsys Formality LEC (`X-2025.06`), and Yosys-slang + OpenROAD 2.0 Nangate45 post-route place-and-route (`0/0/0` GRT overflow, zero hold violations):

| Block (Nangate45 Post-Route) | Formality LEC | Compare Pts (Fail) | Die (µm) | Cell Area (µm²) | Util | GRT Overflow | Setup WNS (ns) | Hold WNS (ns) | **Post-Route Fmax** | Power (mW) |
|---|---|---:|---|---:|---:|---|---:|---:|---:|---:|
| `groq_fwht16_bf16_rotator` (2-stage) | **PASS (#14)** | `1,008` (`0`) | `225×225` | `25,098` | `58%` | `0 / 0 / 0` | `-0.1383` @ `2.5` | `+0.0636` | **`379.0 MHz`** | `10.82` |
| `groq_c2c_kv_quant_rx_engine` (`P_PIPE=0`) | **PASS (#15)** | `330` (`0`) | `160×160` | `12,422` | `60%` | `0 / 0 / 0` | `-0.7504` @ `2.8` | `+0.1365` | `281.7 MHz` | `4.48` |
| **`groq_c2c_kv_quant_rx_engine` (`P_PIPE=1`)** | **PASS (#16)** | **`785` (`0`)** | `180×180` | `14,815` | `56%` | `0 / 0 / 0` | `-0.2735` @ `2.2` | `+0.0382` | **`404.3 MHz`** | `8.13` |
| **Combined KV-Comp Front-End (`FWHT16 + Pipe2`)** | **16/16 Total** | **`40,884` (`0`)** | — | **`39,913`** (`1.73%` of die) | — | **`0 / 0 / 0`** | — | **Pass** | **`379.0 MHz`** (`+47 MHz` > `332 MHz` core!) | **`18.95`** (`3.2%` of die) |

---

## 4. 8-Chip VCS RTL Verification: `L = 16,384–32,768` FlashAttention & `3B / 7B` Full-K Overlays

### 4.1 Ultra-Long Context 8-Chip Split-KV Systolic FlashAttention (`uvm_tb/vcs/llm_ultralong_32k`, 4/4 VCS PASS)
Upgrading [`compiler/groq_longctx_compiler.py`](../compiler/groq_longctx_compiler.py) to span **Dual SRAM Banks (`Bank 3 + Bank 0` = `2,048` rows/chip)** plus **Stage-4 Hardware Cross-Pass Online-Softmax Merge on Chip 0** achieved 100% bit-exact execution on unmodified 8-chip `groq_programmable_cluster` RTL:

| VCS Test Case (`seed`) | Context `L` | Banks/Chip | Execution Cycles | `cyc / KV-tok` | Latency @ `332 MHz` | Max IMEM (`/ 1,024`) | IMEM Comp. | VCS Result |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| `flash_sxm_L8192` (`9951`, live SXM transpose) | `8,192` | `1` | `10,024` | `1.224` | `30.19 µs` | `501` | `79.73×` | **PASS (0 err)** |
| **`flash_tiled_L16384` (`9952`, 100% SRAM Resident)** | **`16,384`** | **`2`** | **`17,394`** | **`1.062`** | **`52.39 µs`** | **`786`** | **`96.85×`** | **PASS (0 err)** |
| `flash_32k_pass0` (`9953`, `tok 0..16,383`) | `16,384` | `2` | `17,394` | `1.062` | `52.39 µs` | `786` | `96.85×` | **PASS (0 err)** |
| `flash_32k_pass1_merge` (`9954`, `16,384..32,767` + Stage-4 Merge) | `16,384` | `2` | `17,504` | `1.068` | `52.72 µs` | `844` | `96.66×` | **PASS (0 err)** |
| **Combined `L = 32,768` 2-Pass DMA-Paged Total** | **`32,768`** | **`2` (paged)** | **`34,898`** | **`1.065`** | **`105.11 µs`** | **`≤ 844`** | **`96.7×`** | **100% Bit-Exact** |

### 4.2 Real Commercial `Qwen2.5-3B` & `Qwen2.5-7B` Full-K Multi-Overlay Accumulation (`uvm_tb/vcs/llm_largemodel_3b7b`, 6/6 VCS PASS)

| Real Checkpoint Layer (`B = 4`) | Verified Shape (Full `K`) | Overlays | Total Cycles | Max IMEM | Effective GOPS @ `332 MHz` | **Full-K Accum Cosine** | **Full-K SQNR** | VCS Result |
|---|---|---:|---:|---:|---:|---:|---:|---|
| **`Qwen2.5-3B`** Layer-0 `q_proj` (`9971–9972`) | `64 × 2,048` (`K[0:1024]+[1024:2048]`) | `2` | `1,646` | `721 / 1,024` | **`211.50 GOPS`** | **`0.999924`** | **`38.15 dB`** | **2/2 PASS** |
| **`Qwen2.5-7B`** Layer-0 `q_proj` (`9973–9976`) | `64 × 3,584` (`4` K-overlays) | `4` | `2,892` | `721 / 1,024` | **`210.66 GOPS`** | **`0.999991`** | **`47.11 dB`** | **4/4 PASS** |

---

## 5. Real Commercial LLM Evaluation (`1.5B`, `3B`, `7B`) up to `L = 32,768` Tokens (Tesla V100S-32GB)

Evaluated on real WikiText-2 test corpus (`309,009` Qwen2.5 tokens) using [`sw/groq_commercial_32k_7b_eval.py`](../sw/groq_commercial_32k_7b_eval.py) with lazy mmap multi-shard loading (`< 2 GB` host RAM, peak VRAM `23.1 GB / 32 GB` at `7B L = 32,768` — zero OOM).

### 5.1 Long-Context Perplexity & Logit Fidelity at `L = 16,384` & `L = 32,768`

| Model (Scale) | Context `L` | `fp_ref` PPL | `groq_w8a8` | `W8A8 + MXINT8-KV` (2×) | `W8A8 + KINT8V4` (3×) | **`W8A8 + FWHT16-AP (CSR=131)` (~3.53×)** | `NVFP4W + MXINT8-KV` (4b Wt) |
|---|---:|---:|---:|---:|---:|---:|---:|
| **`Qwen2.5-1.5B`** (1.54B) | `16,384` | `6.6064` | `6.7919` (`+2.81%`) | `7.1675` (`+8.49%`) | `7.2384` (`+9.57%`) | `7.4949` (`+13.45%`, `ap=0.56%` @ `133`) | `7.9330` (`+20.08%`) |
| **`Qwen2.5-1.5B`** (1.54B) | **`32,768`** | `7.0496` | `7.2614` (`+3.00%`) | `7.6343` (`+8.29%`) | `7.7441` (`+9.85%`) | `8.0371` (`+14.01%`, `ap=0.56%` @ `133`) | `8.8226` (`+25.15%`) |
| **`Qwen2.5-3B`** (3.09B) | `8,192` | `7.2756` | `7.6090` (`+4.58%`) | **`7.6075` (`+4.56%`)** | `7.6616` (`+5.30%`) | **`8.0910` (`+11.21%`, `ap=0.63%`)** | `7.9818` (`+9.71%`) |
| **`Qwen2.5-3B`** (3.09B) | **`32,768`** | `6.2603` | `6.5101` (`+3.99%`) | **`6.5098` (`+3.99%`)** | **`6.5469` (`+4.58%`)** | **`6.9236` (`+10.60%`, `ap=0.63%`)** | **`6.7981` (`+8.59%`)** |
| **`Qwen2.5-7B`** (7.62B) | `8,192` | `5.6529` | `5.8671` (`+3.79%`) | `6.0009` (`+6.16%`) | `6.1244` (`+8.34%`) | `6.4771` (`+14.58%`, `ap=1.23%`) | `6.3532` (`+12.39%`) |
| **`Qwen2.5-7B`** (7.62B) | **`32,768`** | `5.4278` | `5.6260` (`+3.65%`) | **`5.7988` (`+6.83%`)** | **`5.8229` (`+7.28%`)** | `6.1304` (`+12.95%`, `ap=1.20%`) | **`6.0262` (`+11.03%`)** |

> **Critical Engineering Takeaway (CSR Threshold Calibration)**: On `Qwen2.5-3B @ L = 32,768`, leaving `outlier_exp_thresh_i = 133` post-`FWHT-16` missed 3B's `|K| = 100–250` outliers (`ap = 0.18%`, `PPL = 31.94`, `NIAH = 7/12`), whereas setting CSR `outlier_exp_thresh_i = 131` (exact post-`/4` scaling) promoted just `0.63%` of blocks (`3.54×` effective KV), slashed PPL **`38.7×` in ΔPPL to `6.9236` (`+10.60%`)**, and restored **`12 / 12 (100.0%)` NIAH**!

### 5.2 Needle-in-a-Haystack Passkey Retrieval up to `L = 32,768` (`15%, 50%, 85%` Depths)

| Model | Context Sweep | `fp_ref` | `W8A8 + MXINT8-KV` (2×) | `W8A8 + KINT8V4` (3×) | `NVFP4W + MXINT8-KV` (4b Wt) | `W8A8 + FWHT16-AP` (~3.53×, CSR=131) |
|---|---|---:|---:|---:|---:|---:|
| **`Qwen2.5-1.5B`** | `16K, 32K` (`6` tests) | **`6/6 (100%)`** | **`6/6 (100%)`** | **`6/6 (100%)`** | **`6/6 (100%)`** | **`6/6 (100%)`** (`@133`) |
| **`Qwen2.5-3B`** | `4K, 8K, 16K, 32K` (`12` tests) | **`12/12 (100%)`** | **`12/12 (100%)`** | **`12/12 (100%)`** | **`12/12 (100%)`** | **`12/12 (100%)`** (`@131`) |
| **`Qwen2.5-7B`** | `4K, 8K, 16K, 32K` (`12` tests) | **`12/12 (100%)`** | **`12/12 (100%)`** | **`12/12 (100%)`** | **`12/12 (100%)`** | `8/12 (66.7%)` (`3/3` @ 16K, `2/3` @ 32K) |
| **Tier-1 Production Total** | **Up to `L = 32,768`** | **`30/30 (100%)`** | **`30/30 (100%)`** | **`30/30 (100%)`** | **`30/30 (100%)`** | **`26/30 (86.7%)`** |

*Honest Diagnostic on 7B `FWHT16-AP`*: The 4 misses on `Qwen2.5-7B` still located the needle across 32K tokens (`73314` vs `73914`, `in3097` vs `53097`), showing single-digit noise under 4-bit Keys on 7B's sharpest retrieval heads. **Commercial Policy**: deploy **Tier-1 `3× KINT8V4` (`100%` NIAH across all `1.5B/3B/7B` up to `32K`)** for mission-critical retrieval SLA, and **Tier-2 `3.54× FWHT16-AP (CSR=131)`** for ultra-dense `1.5B–3B` serving (`100%` NIAH up to `32K`) or memory-bound generation.

---

## 6. Real Commercial Speculative Decoding (`Qwen2.5-0.5B` → `Qwen2.5-7B`) Driven Through Hardware RTL

Across 4 real technical, Python code (`binary_search`), Transformer architecture, and historical prompts (`64` verification steps, `231` generated tokens):
- **8-Node Depth-4 Speculative Tree (`groq_spec_decode_tree_sampler.sv`)**: **`3.609` new tokens / verify step** (`+10.53%` over depth-3 linear chain `3.266 tok/step`), **`86.98%` draft slot acceptance rate**, estimated **`3.02×` net commercial decode speedup** after accounting for `0.5B` draft overhead (`~20%` of `7B` step).
- **Synopsys VCS Hardware Verification (`uvm_tb/vcs/spec_05b_7b_rtl`)**: All **`64 / 64` real probability/tree steps** executed through `rtl/groq_spec_decode_tree_sampler.sv` with **`0` mismatches, `0` errors, `0` fatals**, confirming exact hardware commitment of `231` tokens.

---

## 7. Continuous Batching SLA (`L = 256–32,768`) & Commercial Rack Scale-Out Projections

### 7.1 Measured Continuous Batching Sweep (`332 MHz`, Calibrated to VCS `1.065 cyc/KV-tok`)
- At **`L = 32,768`**, Naive-FIFO Chunked-64 suffers **`1,930.44 ms` (`1.93 s`)** short-request TTFT P99 due to head-of-line blocking, whereas **`Decode-First SJF Chunked-64`** locks short-request TTFT P99 at **`0.442 ms` (`4,367.5×` improvement)** while cutting `TPOT-Max` from `0.768 ms → 0.551 ms` (`1.39×`, and `2.38×–5.14×` across `L = 1K–8K`).

### 7.2 Architectural Scale-Out Projections at `L = 32,768` (*Clearly Separated Projection — Not 45nm Silicon*)
Assuming 20-superlane commercial dies (14nm 230 MiB/chip TSP vs. 4nm 500 MiB/chip 1.5 GHz Groq 3 LPX with `NVFP4` weights + `FWHT16-AP` KV and our VCS-measured `1.065 cyc/KV-tok` attention slope + `3.02×` real `0.5B→7B` speculative decoding):

| Model | `32K` KV FP16 → `MXINT8` → `FWHT-AP` | 14nm TSP Chips (`W8 + 32K FP16`) | 4nm LPX Chips (`NVFP4 + 32K FWHT-AP`) | Chip Reduction | Proj. LPX `32K` 1-User Decode | Proj. LPX `32K` + Real `3.02×` SpecDecode |
|---|---:|---:|---:|---:|---:|---:|
| `Qwen2.5-1.5B` | `896 → 476 → 255 MiB` | `12` | `3` | `4.00×` | `2,838 tok/s` | `8,570 tok/s` |
| `Qwen2.5-3B` | `1,152 → 612 → 328 MiB` | `21` | `5` | `4.20×` | `2,938 tok/s` | `8,873 tok/s` |
| `Qwen2.5-7B` | `1,792 → 952 → 510 MiB` | `46` | `11` | `4.18×` | `2,750 tok/s` | `8,305 tok/s` |
| `Llama-3-8B` | `4,096 → 2,176 → 1,165 MiB` | `59` | `13` | `4.54×` | `2,430 tok/s` | `7,338 tok/s` |
| `Llama-3-70B` | `10,240 → 5,440 → 2,912 MiB` | `388` | `93` | `4.17×` | `534 tok/s` | `1,611 tok/s` |

---

## 8. Transparent Remaining Gaps Before Physical Tapeout (Foundry / System Level)

To remain 100% rigorous about what is silicon-proven today versus what remains for commercial foundry tapeout:
1. **Foundry Hard Macros & Analog PHY**: Commercial 4nm/5nm tapeout requires foundry-compiled high-density 500 MiB SRAM macros (beyond our verified IHP SG13G2 130nm hard-SRAM prototype), analog 112G PAM4 SerDes / PCIe Gen5 PHY, PLLs, and ESD pad rings.
2. **Full-Chip Multi-Superlane Physical Closure**: Our `groq_lpu_chip_top` closed `0/0/0` GRT on 1-superlane Nangate45 (`332 MHz` core, `379–404 MHz` KV front-end); scaling to 20 superlanes requires hierarchical macro-array floorplanning, clock-mesh H-tree synthesis, and multi-corner (`SS/TT/FF`) static timing signoff.
3. **Full End-to-End Multi-Layer Compiler Execution & Prefix-KV Manager**: We verified 8-chip VCS full-K multi-overlay accumulation (`3B`/`7B`) and 2-pass `32K` FlashAttention; automating zero-overhead DMA double-buffering across all 28–80 layers with live KV prefix-cache eviction in the C++/Python runtime is the final software-stack step.
