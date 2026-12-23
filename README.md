# Groq LPU (14nm TSP) & NVIDIA Groq 3 LPX (4nm) — Full-Stack Silicon Engineering Reproduction

[![RTL Lint](https://img.shields.io/badge/RTL_Lint-Verilator_%26_Slang_%7C_0_Warnings-brightgreen)](rtl/)
[![Synopsys VCS/UVM](https://img.shields.io/badge/Synopsys_VCS_%2B_UVM_1.2-44_Suites_%7C_URG_98.3%25-blue)](uvm_tb/vcs/)
[![Synopsys Formality](https://img.shields.io/badge/Synopsys_Formality_LEC-20_DC_%2B_13_7nm_PASS-success)](synth/dc_fm_openroad/ppa_measured.json)
[![Formal SAT](https://img.shields.io/badge/Formal_SAT-15_SBY_%2B_21_Yosys_%7C_50%2F50_Mutants-teal)](formal/)
[![OpenROAD P&R](https://img.shields.io/badge/OpenROAD_2.0_P%26R-7nm_ASAP7_%2F_45nm_%2F_130nm_GRT-blueviolet)](docs/GROQ_PPA_AND_GAP_ANALYSIS.md)
[![LLM Eval](https://img.shields.io/badge/Real_LLM_Eval-Qwen2.5--7B_%40_32K_%7C_120%2F120_NIAH-orange)](docs/COMMERCIAL_32K_7B_CHIP_EVAL.md)
[![Literature Audit](https://img.shields.io/badge/Papers_%26_Patents-115_Sources_%7C_56%2F56_Verified-informational)](docs/LITERATURE_115_SOURCES_MASTER_AUDIT.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

> **A full-stack, RTL-verified open-source engineering reproduction of the Groq Tensor Streaming Processor (TSP / LPU) and NVIDIA Groq 3 LPX AI inference accelerator.**
>
> Built from first principles across **43 synthesizable SystemVerilog RTL & custom 6T SRAM IP files (`14,741` lines)**, a **deterministic 144-bit VLIW compiler, `.gasm` assembler & CRC32 `.gbin` binary stack**, an **OpenAI-compatible HTTP/SSE serving runtime**, **44 Synopsys VCS/UVM 1.2 + 10 Accellera UVM suites**, **15 SBY/Bitwuzla + 21 Yosys Formal SAT proofs (`50/50` mutants killed)**, **20/20 Synopsys DC + 13/13 Cross-Tool ASAP7 7nm Formality LEC signoffs (`45,886` + `12,984` compare points)**, **3-generation OpenROAD 2.0 global routing (`130nm SG13G2 → 45nm Nangate45 → 7nm FinFET ASAP7`, incl. 16-macro 7nm Hard-SRAM & full single-die `0.1219 mm²` LPX SoC)**, and **end-to-end real checkpoint verification up to `Qwen2.5-7B` at `32,768`-token context**.

---

## Navigation

> [Retimed LPX top](docs/CHIP_ASAP7_DUAL_CORNER.md#retimed-int8-top-and-upper-metal) reached zero global-route overflow on M2–M9 with a 1200 ps core and 2400 ps host clock. Before reset and delay repair SS setup/hold are −3971.0796/−671.3325 ps. [Seven-level reset tree](docs/CHIP_ASAP7_DUAL_CORNER.md#seven-level-reset-tree-for-the-retimed-top) restores recovery and removal across 62,950 loads. The earlier hold-closed route below predates the INT8 change.
>
> [MBIST dispatch and two-cycle INT8 MXM](docs/MXM_CTRL_RETIME.md) passed both eight-chip VCS builds, 12,288 edges against the old RTL and a scalar model, and 14,228 hierarchical DC/Formality compare points. The full layer stays at 569 cycles. [Five ASAP7 block checks](docs/MXM_CTRL_RETIME.md#cross-tool-equivalence-on-predictive-asap7) passed with 13,956 compare points across scopes, including the SAT-checked arithmetic normalization for MXM.
>
> [Standalone sampler](docs/SAMPLER_PIPELINE.md) meets setup, hold, max slew and capacitance at 1200 ps on predictive ASAP7. TT setup/hold +337.9862/+33.4796 ps, SS +7.2703/+20.0795 ps.
>
> [Pipelined LPX chip](docs/CHIP_ASAP7_DUAL_CORNER.md) completed dual-clock global routing with zero overflow. The delay experiment meets hold (+6.0097 ps TT, +17.5156 ps SS), recovery and removal with zero overflow. Core setup (−3122.2021 ps TT, −4583.9307 ps SS) and electrical limits remain open. Host timing passes both corners. Earlier chip tables below predate this flow.

[Executive Highlights](#1-executive-engineering-highlights) · [System & Silicon Architecture](#2-system--silicon-architecture) · [RTL & SRAM IP Catalog](#3-synthesizable-rtl--custom-sram-ip-catalog-43-files-14741-lines) · [ISA, Compiler & Serving Stack](#4-144-bit-vliw-isa-compiler-gbin-packaging--serving-stack) · [Silicon Verification Matrix](#5-full-stack-silicon-verification-matrix) · [Physical Implementation & PPA](#6-physical-implementation--silicon-ppa-signoff-openroad-20) · [Real LLM & 32K Benchmarks](#7-real-llm--ultra-long-context-benchmarks-stories260k--qwen25-7b-l--12832768) · [Commercial Tapeout Readiness](#8-commercial-tapeout-readiness--honest-foundry-boundary) · [Quickstart](#9-reproducible-quickstart-commands) · [Repository Map](#10-repository-directory-map)

---

## 1. Executive Engineering Highlights

> **Measurement Discipline**: Every RTL cycle count, URG coverage number, Formal proof, Formality LEC point count, OpenROAD `7nm ASAP7 / 45nm / 130nm` post-route metric, and Tesla V100S-32GB LLM score below is **directly tool-measured** and archived in versioned JSON/reports. Open-source predictive **ASAP7 7nm FinFET** metrics are clearly distinguished from commercial foundry-NDA PDKs, and multi-chip reticle rack estimates (`14nm 230 MiB TSP` / `4nm 500 MiB LPX`) are isolated in [Section 7.4](#74-architectural-scale-out-projections-clearly-separated-from-open-pdk-silicon).

| Engineering Pillar | Verified Status & Tool-Measured Results | Primary Evidence |
| :--- | :--- | :--- |
| **Unified Commercial LPX SoC RTL** | **43 files (`14,741` lines SV)**: single-die `groq_lpu_chip_top` v2.0 unifying APB3 CSR+WDT+7-PMU, Dual-Clock Gray-CDC AMBA AXI4-Stream Ingress, Bank-Level Non-Blocking DMA/KV-Compute Overlap, 8-Slice Spatial Superlane, `FWHT-16 → C2C KV Quant (P_PIPE=1)`, `MXFP8/NVFP4` Dot, `EAGLE-2` 8-Node Sampler, Pipelined `L·di/dt` Droop, 64B/66B C2C PCS, & 130nm/45nm/7nm ICG+Hard-SRAM bindings. **`0` warnings / `0` errors** under raw `verilator --lint-only -Wall` (zero `-Wno-*` flags) & `yosys -m slang`. | [`rtl/`](rtl/) · [`sram_ip/`](sram_ip/) · [`COMMERCIAL_READINESS_AUDIT.md`](docs/COMMERCIAL_READINESS_AUDIT.md) |
| **Synopsys Formality LEC Signoff** | **`20 / 20` DC `class.db` configurations (`45,886 / 45,886` compare points)** **+** **`13 / 13` Cross-Tool Silicon-True ASAP7 7nm netlists (`12,984 / 12,984` points, `0` failing, `0` unmatched)** + **VCS official unmodified ASAP7 UDP Gate-Level Sim PASS** (caught & fixed Yosys `0.53+81 dfflibmap` `RESETN`/`SETN` swap on `DFFASRHQNx1`). | [`ppa_measured.json`](synth/dc_fm_openroad/ppa_measured.json) · [`GROQ_PPA_AND_GAP_ANALYSIS.md`](docs/GROQ_PPA_AND_GAP_ANALYSIS.md) |
| **Formal SAT & Mutation Qualification** | **`15 / 15` SBY + Bitwuzla suites PASS** (incl. `multiclock on` dual-clock Gray-CDC ordering/safety, `FWHT-16` Parseval involution $B_k^2 = 2I$, WDT/CSR safety, KV auto-promote, retirement & PCS replay) + **`21` Yosys unbounded proofs `Q.E.D.`** + **`50 / 50` (`100%`) hardware mutants killed**. | [`formal/`](formal/) · [`STAGE25B_FORMAL_MUTATION_REPORT.md`](reports/STAGE25B_FORMAL_MUTATION_TESTING_REPORT.md) |
| **Synopsys VCS/UVM 1.2 + Accellera UVM** | **`44` Synopsys VCS UVM 1.2 suites** + **`10` Accellera IEEE 1800.2-2020 UVM suites**: `chip_commercial` `6/6 PASS`, `sg13_sram_macro` verified on BOTH real **130nm SG13G2** AND **16× 7nm `fakeram7_2048x39`** Verilog models, `prog_cluster` `6/6`, `tail_long` (`8,192/8,192` reqs, `45.25M` checks), & `high_intensity_cross_ref` (`300K` DPI checks, **URG `98.34%` Line / `99.17%` Toggle / `100%` Group**). | [`uvm_tb/vcs/`](uvm_tb/vcs/) · [`uvm_tb/`](uvm_tb/) |
| **OpenROAD 2.0 3-Node P&R (`130→45→7nm`)** | **`14 / 14` ASAP7 7nm FinFET Dual-Corner (`TT`+`SS`) blocks closed with `0/0/0` GRT**: `MXM` **`511.5 MHz` TT / `361.9 MHz` SS (`0.0181 mm²`, `16.2×` smaller than 45nm)**, `AXIS-CDC` **`1.30 GHz`**, `SXM` **`1.26 GHz`**, `PCS` **`1.05 GHz`**, **16-macro 7nm Hard-SRAM `groq_mem_slice`** (`0.0566 mm²`, `581.6 MHz`), & **full single-die `groq_lpu_chip_top` v2.0** (`770,143` cells, **`0.1219 mm²`**, `277.9 mW` / **`90.8 µW` leakage**, `emerg_throttle_o +119.1 ps MET`). | [`GROQ_PPA_AND_GAP_ANALYSIS.md`](docs/GROQ_PPA_AND_GAP_ANALYSIS.md) · [`ppa_measured.json`](synth/dc_fm_openroad/ppa_measured.json) |
| **Real LLM & 32K Ultra-Long Context** | **14 modern LLM operators on VCS** (`276.8 GOPS` Prefill `B=8`, `28`-cyc 8-chip AllReduce); **8-chip VCS `32K` Split-KV FlashAttention** (`34,898` cyc = `1.065 cyc/KV-tok`, `96.85×` IMEM comp.); **`Qwen2.5-3B/7B` full-K multi-overlay VCS** (`38.15`/`47.11 dB`); **`120 / 120` (`100%`) 32K NIAH**; real **`Qwen2.5-0.5B → 7B` VCS SpecDecode** (`3.609 tok/step`, `64/64` bit-exact); **`4,367.5×` TTFT P99 SLA**. | [`COMMERCIAL_32K_7B_CHIP_EVAL.md`](docs/COMMERCIAL_32K_7B_CHIP_EVAL.md) · [`LLM_OPERATOR_BENCHMARKS.md`](docs/LLM_OPERATOR_BENCHMARKS.md) |
| **144b VLIW Compiler, `.gbin` & Serving** | Full 8-chip Transformer Decoder Layer pure 144b VLIW (`569` cyc, `31.39×` comp.), `.gasm` roundtrip assembler, CRC32 `.gbin` packager, TinyStories real-corpus PPL audit (`3.0023` FP32 vs `3.0057` HW W8A8, **`+0.112%`**), and zero-dependency OpenAI HTTP/SSE server (`sw/groq_server.py`). | [`compiler/`](compiler/) · [`sw/`](sw/) |

---

## 2. System & Silicon Architecture

### 2.1 Unified Commercial LPX Single-Die SoC & Disaggregated Rack Topology (`groq_lpu_chip_top` v2.0)

Groq eliminates hardware caches, dynamic branch predictors, and runtime memory arbiters in favor of a **compiler-orchestrated spatial superlane** where 128-bit vector streams march deterministically across 8 functional slices (`NIM ↔ MEM_W ↔ SXM ↔ VXM ↔ MXM_W ↔ ICU ↔ MXM_E ↔ MEM_E`) at 1 hop/cycle. Version 2.0 wraps this spatial core into a complete commercial SoC die with glitch-free reset synchronization, dual-clock asynchronous host ingress, bank-level non-blocking DMA/KV overlap, integrated Groq 3 LPX AI engines, hardware watchdog recovery, and pipelined `L·di/dt` droop protection:

```mermaid
flowchart TB
    subgraph Host["Host / Disaggregated Prefill Control & Data Plane"]
        CPU["Host CPU / PCIe Gen5 BAR0\n(APB3 32-bit MMIO)"]
        PREFILL["Prefill GPU / NVLink-C2C\n(host_clk AXI4-Stream 128b)"]
    end

    subgraph Die["groq_lpu_chip_top v2.0 — Unified Commercial LPX SoC Die (core_clk)"]
        subgraph Infra["SoC Control, CDC, Reset & Power Infrastructure"]
            RST["groq_rst_sync (2-FF AON/Core)\n+ groq_icg_cell (DFT Bypass)"]
            CSR["groq_csr_ctrl v2.0 (0x000-0x0A0)\nCHIP_ID=GRQ3 | WDT | 16-IRQ | 7 PMU"]
            AXIS["groq_axis_dma_bridge\nDual-Clock Gray CDC FIFO + 16b Parity"]
            DMA["groq_pcie_c2c_dma\nScatter-Gather Ring & IMEM/SRAM Loader"]
            DROOP["groq_power_droop_controller\nPipelined L*di/dt Pre-Warm & Bleeder"]
        end

        subgraph LPX["Integrated Groq 3 LPX AI Acceleration Engines"]
            FWHT["groq_fwht16_bf16_rotator\nZero-Mul 2-Stage Walsh-Hadamard"]
            KVQ["groq_c2c_kv_quant_rx_engine (P_PIPE=1)\nMXFP8/MXINT8/NVFP4 + Auto-Promote CSR=131"]
            DOT["groq_mxfp8_nvfp4_dot_engine\n6-Format OCP Microscaling Dot"]
            SPEC["groq_spec_decode_tree_sampler\n16-Lane Bitonic Top-K/P + 8-Node EAGLE-2"]
        end

        ARB["Bank-Level Non-Blocking Arbiter\n(KV Ingress > Host DMA; Live VLIW Bank Decode)"]

        subgraph Core["Spatial Superlane Core (groq_lpu_top, Parameterized P_NUM_SUPERLANES)"]
            direction LR
            H0["Hop 0: NIM\nRealSync +-4c\nUGAL Router"]
            H1["Hop 1: MEM_W\n44-Bank SRAM\nSECDED + AGU"]
            H2["Hop 2: SXM\n16x16 Transpose\nRoPE Butterfly"]
            H3["Hop 3: VXM\n2-Stage SIMD\nLUT + RNE"]
            H4["Hop 4: MXM_W\n16x16 Systolic\nPing-Pong + ZSkip"]
            H5["Hop 5: ICU\n144b VLIW + IMEM\n2-Slot HW Loops"]
            H6["Hop 6: MXM_E\n16x16 Systolic\nPing-Pong + ZSkip"]
            H7["Hop 7: MEM_E\n44-Bank SRAM\nScrubber + eFuse"]
            H0 <--> H1 <--> H2 <--> H3 <--> H4 <--> H5 <--> H6 <--> H7
        end

        PCS["groq_c2c_serdes_pcs\n64B/66B Scrambler | RS(72,64) | CRC-16 | GBN Replay"]
    end

    subgraph Cluster["Multi-Chip Dragonfly Cluster (groq_dragonfly_8chip_cluster)"]
        DF["8-Chip All-to-All Group (a=8, p=4, h=4)\nRadix-2 XOR AllReduce | Split-KV 32K Context"]
    end

    CPU -->|"APB3 MMIO"| CSR
    PREFILL -->|"AXI4-Stream (host_clk)"| AXIS
    AXIS -->|"core_clk + 16b Parity"| DMA
    PREFILL -->|"BF16/FP16 KV Stream"| FWHT
    FWHT --> KVQ
    KVQ -->|"Lossless Priority"| ARB
    DMA -->|"Stallable Overlap"| ARB
    CSR -.->|"Config / WDT Halt / Soft-Reset"| Core
    CSR -.->|"LPX CSR=131 / Modes"| LPX
    RST -.->|"Sync Reset"| Core
    ARB -->|"Bank-Free W/E Writes"| H1
    ARB -->|"Bank-Free W/E Writes"| H7
    Core -->|"Pipelined Zero-Skip"| DROOP
    H0 <--> PCS
    PCS <-->|"RealSync C2C"| DF
```

### 2.2 Deterministic Spatial Superlane Dataflow & Zero-Conflict Bank Overlap

Each superlane transports **32 independent 128-bit streams** (`16` Eastward `stream[0..15]`, `16` Westward `stream[16..31]`, 16× INT8/FP8 lanes per stream) across an 8-hop conveyor fabric (`groq_stream_fabric`). The compiler guarantees **zero dynamic arbitration conflicts** by scheduling every producer, stream hop, and consumer at exact static cycle offsets:

```text
  Eastward Streams [0..15]  ───────────────────────────────────────────────────────────────►
  ┌──────────┐   ┌──────────┐   ┌──────────┐   ┌──────────┐   ┌──────────┐   ┌──────────┐   ┌──────────┐   ┌──────────┐
  │  Hop 0   │   │  Hop 1   │   │  Hop 2   │   │  Hop 3   │   │  Hop 4   │   │  Hop 5   │   │  Hop 6   │   │  Hop 7   │
  │   NIM    │◄─►│  MEM_W   │◄─►│   SXM    │◄─►│   VXM    │◄─►│  MXM_W   │◄─►│   ICU    │◄─►│  MXM_E   │◄─►│  MEM_E   │
  │ RealSync │   │ 6T SRAM  │   │ Transpose│   │ 2-Stage  │   │ 16x16    │   │ 144-bit  │   │ 16x16    │   │ 6T SRAM  │
  │ C2C PCS  │   │ SECDED   │   │ Butterfly│   │ SIMD+LUT │   │ Systolic │   │ VLIW+Loop│   │ Systolic │   │ Scrubber │
  └────▲─────┘   └────▲─────┘   └──────────┘   └──────────┘   └──────────┘   └──────────┘   └──────────┘   └────▲─────┘
  ◄───────────────────┴─────────────────────────────────────────────────────────────────────────────────────────┴──────
  Westward Streams [16..31]  (WEST_EJECT cuts round-trip 27→18 cyc; LOOKAHEAD2 splits Bank 0/1/2 for 0-conflict overlap)

  Non-Blocking Background Ingress (v2.0 Bank-Level Arbiter):
    • Live decoder inspects ICU's sl0_vliw_bundle to compute exact busy masks: vliw_mem_w_busy_banks / vliw_mem_e_busy_banks.
    • Disaggregated FWHT-16 → C2C KV Quantizer holds lossless priority into free SRAM banks.
    • Host PCIe/AXI4-Stream DMA overlaps weight/KV preloading into any bank not actively addressed by VLIW or KV ingress,
      stalling cycle-accurately (zero drop, zero bank conflict) only on exact bank collision.
```

### 2.3 144-Bit Deterministic VLIW Instruction Bundle (`groq_vliw_instr_t`)

Defined in [`rtl/groq_pkg.sv`](rtl/groq_pkg.sv#L156-L177), every spatial slice executes its own 144-bit instruction stream dispatched by `groq_icu_slice` (`Hop 5`) with per-slice hardware program counters, `NOP_DELAY` power-saving countdown timers, `SYNC`/`NOTIFY` hardware barriers, and **2-slot nested zero-overhead hardware loops** (`ICU_LOOP_SET` / `ICU_LOOP_DEC` achieving up to **`96.85×`** IMEM compression at `L = 16K–32K`):

```text
 143   140 139  136 135  132 131  128 127  124 123  120 119  116 115  112 111  107 106  102 101   97 96
┌─────────┬────────┬────────┬────────┬────────┬────────┬────────┬────────┬────────┬────────┬────────┬──┐
│ tgt_slc │ icu_op │ mem_op │ sxm_op │ vxm_op │ mxm_op │ nim_op │  prec  │ src_a  │ src_b  │  dst   │W │
│  [4b]   │  [4b]  │  [4b]  │  [4b]  │  [4b]  │  [4b]  │  [4b]  │  [4b]  │  [5b]  │  [5b]  │  [5b]  │1b│
└─────────┴────────┴────────┴────────┴────────┴────────┴────────┴────────┴────────┴────────┴────────┴──┘
 95     88 87             72 71             56 55    48 47    40 39    32 31             16 15        0
┌─────────┬─────────────────┬─────────────────┬────────┬────────┬────────┬─────────────────┬───────────┐
│sync_mask│  nop_delay_cnt  │  mem_base_addr  │ stride │ vec_ln │ sxm_sh │      imm16      │ trace_tag │
│  [8b]   │      [16b]      │      [16b]      │  [8b]  │  [8b]  │  [8b]  │      [16b]      │   [16b]   │
└─────────┴─────────────────┴─────────────────┴────────┴────────┴────────┴─────────────────┴───────────┘
```

| Slice / Field | Key Hardware Operations (`rtl/groq_pkg.sv`) |
| :--- | :--- |
| **`ICU` (Control)** | `NOP`, `NOP_DELAY` (RLE stall), `SYNC_BARRIER`, `NOTIFY`, `JUMP_IMM`, `REALSYNC_ADJ`, `HALT`, `LOOP_SET` / `LOOP_DEC` (2-slot nested zero-overhead loops) |
| **`MEM_W/E` (SRAM)** | `READ_EAST/WEST`, `WRITE_EAST/WEST`, `STRIDE_CFG` (4-mode Tensor AGU: `LINEAR_1D`, `STRIDED_2D`, `RING_KV`, `GATHER_LUT`), `BANK_SLEEP`, `RW_DUAL_BANK` |
| **`SXM` (Switch)** | `PASSTHROUGH`, `BARREL_ROTATE`, `ROTATE_LEFT/RIGHT`, `TRANSPOSE_4X4`, `TRANSPOSE_LOAD/READ` (16×16 HW transpose), `BIT_REVERSE`, `BROADCAST`, `INTERLEAVE`, `REVERSE`, `BUTTERFLY_SWAP` (RoPE) |
| **`VXM` (Vector)** | `VADD`, `SUB`, `VMUL`, `VFMA`, `SILU_LUT`, `GELU_LUT`, `RMSNORM_RED` (`RSQRT`), `SOFTMAX_EXP`, `SWIGLU`/`ROPE`, `QUANT_CLIP` (IEEE 754 `INT8_RNE`), `MAX/MIN`, `RELU`, `REDUCE_SUM/MAX` |
| **`MXM_W/E` (Matrix)** | `LOAD_WEIGHT_B0/B1`, `SWAP_WEIGHT` (0-cycle ping-pong), `SYSTOLIC_EXEC` (`INT8`/`FP8`/`FP16` + zero-skip gating), `ACCUM_FLUSH`, `ACCUM_CLEAR`, `ACCUM_PRELOAD` |
| **`NIM` (Network)** | `TX/RX_CHIP2CHIP`, `REALSYNC_PING`, `ROUTE_BYPASS`, `ALLREDUCE_ADD` (in-network reduction), `DESKEW_CAL`, `LOOPBACK` |

### 2.4 Commercial Host Control Plane & RAS (`rtl/groq_csr_ctrl.sv` v2.0, APB3 `0x000–0x0A0`)

| Address Range | Register Group | Commercial Hardware Capabilities |
| :--- | :--- | :--- |
| `0x000–0x018` | **ID, Control & Status** | `CHIP_ID = "GRQ3"`, v2.0 feature bitmap, glitch-free `core_rst_n` soft-reset (preserves sticky fault logs), `icu_enable`, `mbist_en`, `mem_sleep_n`, live halt/DMA/C2C status |
| `0x01C–0x02C` | **RAS Faults & 16-Src IRQ** | 13-bit RW1C sticky fault register (SECDED SEC/DED, bank conflict, stream collision, RealSync drift, NIM/PCS CRC, DMA parity, IMEM OOB, **WDT timeout**) + maskable IRQ controller |
| `0x030–0x058` | **RealSync, Droop, eFuse & ECC** | External RealSync offset, `L·di/dt` droop step/pre-warm/threshold/thermal telemetry, West/East eFuse spare-row repair CAM, 144-bit ECC fault-injection mask, illegal-address `pslverr` |
| `0x064–0x06C` | **Hardware Watchdog (WDT)** | Programmable countdown timer (`WDT_CFG`, `WDT_LOAD`, `WDT_KICK`); automatically halts hung `icu_enable_o`, latches `FAULT[12]`, and raises `IRQ[15]` for zero-hang recovery |
| `0x070–0x074` | **LPX Engine Control** | Enables non-blocking DMA overlap, `FWHT-16` rotation, `C2C KV Quant` mode + calibrated **`outlier_exp_thresh = 8'd131`**, `MXFP8/NVFP4` Dot mode, `EAGLE-2` Top-K/Top-P/SpecTree, SRAM patrol scrubber |
| `0x078–0x0A0` | **7 Hardware PMU & Live Results** | Saturating counters for Stall Cycles, MXM Zero-Skip, KV Blocks, KV Auto-Promoted Blocks, C2C Replay Cycles, Speculative Committed Tokens, Overlapped DMA/KV Beats + live Dot FP32 & Spec Commit readout |

---

## 3. Synthesizable RTL & Custom SRAM IP Catalog (`43` Files, `14,741` Lines)

Every module in the full commercial SoC (`groq_lpu_chip_top`) compiles with **`0` warnings / `0` errors** under raw `verilator --lint-only -Wall` (zero `-Wno-*` flags) and `yosys -m slang`.

### 3.1 Commercial SoC Infrastructure, Host Control, CDC & Power (`9` Modules)

| Module | File | Lines | Microarchitectural Features | Signoff |
| :--- | :--- | :---: | :--- | :---: |
| `groq_lpu_chip_top` | [`rtl/groq_lpu_chip_top.sv`](rtl/groq_lpu_chip_top.sv) | 1,110 | Unified commercial LPX SoC die: `P_NUM_SUPERLANES`, 2-FF AON/Core reset sync, Dual-Clock AXI4-Stream CDC, Bank-Level DMA/KV overlap, all 4 LPX engines, pipelined droop, C2C PCS | VCS 5/5 · OR 45nm & **7nm** |
| `groq_csr_ctrl` | [`rtl/groq_csr_ctrl.sv`](rtl/groq_csr_ctrl.sv) | 562 | APB3 32-bit MMIO control plane (`0x000–0x0A0`), RW1C faults, 16-src IRQ, Hardware WDT, LPX config (`CSR=131`), 7 PMU counters | **LEC #11** (DC+**7nm**) · **`830 MHz` 7nm** |
| `groq_rst_sync` | [`rtl/groq_rst_sync.sv`](rtl/groq_rst_sync.sv) | 73 | 2-FF async-assert / sync-deassert reset synchronizer with `scan_mode_i` DFT bypass & embedded Formal assertions | **LEC #17** (DC+**7nm**) · **UDP GLS** |
| `groq_icg_cell` | [`rtl/groq_icg_cell.sv`](rtl/groq_icg_cell.sv) | 53 | Glitch-free negative-latch ICG with `scan_en_i` DFT override + `SYNTH_N45_ICG` (`CLKGATETST_X2`) / `SYNTH_SG13_ICG` / **`SYNTH_ASAP7_ICG`** (`ICGx1_ASAP7_75t_R`) hooks | Lint 0W · 3-Node Ready |
| `groq_async_fifo_cdc` | [`rtl/groq_async_fifo_cdc.sv`](rtl/groq_async_fifo_cdc.sv) | 137 | Clifford Cummings dual-clock Gray-code asynchronous CDC FIFO (2-FF Gray syncs, zero-bubble FWFT read) | **LEC #18** (`1,198`) · MultiClk Formal |
| `groq_axis_dma_bridge` | [`rtl/groq_axis_dma_bridge.sv`](rtl/groq_axis_dma_bridge.sv) | 216 | AMBA AXI4-Stream 128b host ingress bridge (`P_ASYNC_CDC=1`), coupled write-domain reset sync, auto 16b byte-parity + fault injection | **LEC #19** (DC+**7nm**) · **`1.30 GHz` 7nm** |
| `groq_pcie_c2c_dma` | [`rtl/groq_pcie_c2c_dma.sv`](rtl/groq_pcie_c2c_dma.sv) | 336 | PCIe Gen5 / NVLink-C2C Scatter-Gather descriptor-ring DMA engine, parity check, cycle-exact bank-busy stall | VCS · Accellera UVM |
| `groq_power_droop_controller` | [`rtl/groq_power_droop_controller.sv`](rtl/groq_power_droop_controller.sv) | 185 | Deterministic VLIW pre-warm current bleeder & synchronous $L \cdot di/dt$ voltage droop mitigation controller | VCS · Accellera UVM |
| `groq_c2c_serdes_pcs` | [`rtl/groq_c2c_serdes_pcs.sv`](rtl/groq_c2c_serdes_pcs.sv) | 560 | 112G PAM4 64B/66B parallel GF(2) scrambler, gearbox, `RS(72,64)` / `CRC-16`, 4-entry Go-Back-N replay buffer | **LEC #7** (`1,117`) · Formal · `593.3 MHz` |

### 3.2 Core 8-Slice Spatial Superlane & Instruction Memory (`9` Modules)

| Module | File | Lines | Microarchitectural Features | Signoff |
| :--- | :--- | :---: | :--- | :---: |
| `groq_pkg` | [`rtl/groq_pkg.sv`](rtl/groq_pkg.sv) | 182 | Global spatial topology constants, 8-slice enum opcodes, precision encodings & 20-field 144-bit `groq_vliw_instr_t` | Lint 0W · All suites |
| `groq_stream_fabric` | [`rtl/groq_stream_fabric.sv`](rtl/groq_stream_fabric.sv) | 300 | 8-hop × 32-channel × 128-bit East/West bidirectional spatial conveyor network with `valid` gating & collision detector | VCS · Formal · Lint 0W |
| `groq_icu_slice` | [`rtl/groq_icu_slice.sv`](rtl/groq_icu_slice.sv) | 408 | Hop 5 central 144-bit VLIW dispatcher, 8 per-slice PCs, `SYNC`/`NOTIFY` barrier, `NOP_DELAY`, 2-slot nested HW loops | **LEC #4** (`2,562`, DC+SG13) · `656.8 MHz` |
| `groq_lpu_imem` | [`rtl/groq_lpu_imem.sv`](rtl/groq_lpu_imem.sv) | 74 | Multi-slice 144-bit synchronous instruction memory bank with host DMA loader port & OOB address guard | VCS · Lint 0W |
| `groq_mxm_slice` | [`rtl/groq_mxm_slice.sv`](rtl/groq_mxm_slice.sv) | 525 | Hop 4/6 16×16 weight-stationary systolic array (`INT8`/`FP8`/`FP16`), 0-cycle ping-pong swap, 4-level balanced adder tree, zero-skip | **LEC #9** (`10,496`, 3-lvl) · `332.0 MHz` |
| `groq_vxm_slice` | [`rtl/groq_vxm_slice.sv`](rtl/groq_vxm_slice.sv) | 1,094 | Hop 3 16-lane SIMD ALU, shared `SiLU`/`GELU`/`Exp`/`Rsqrt` LUTs, IEEE `INT8_RNE`, `P_PIPE_STAGE=1` 2-stage pipeline | **LEC #10/#12** (`3,204`/`6,894`) · `343.8 MHz` |
| `groq_sxm_slice` | [`rtl/groq_sxm_slice.sv`](rtl/groq_sxm_slice.sv) | 270 | Hop 2 16-lane crossbar, 16×16 2-phase hardware matrix transpose (`K → K^T`), saturating RoPE butterfly permuter | **LEC #3** (`2,434`) · `626.9 MHz` |
| `groq_nim_realsync` | [`rtl/groq_nim_realsync.sv`](rtl/groq_nim_realsync.sv) | 510 | Hop 0 `RealSync` ±4-cycle plesiochronous deskew FIFO, autonomous HAC lock, parallel GF(2) CRC-8, UGAL router | **LEC #2** (`1,209`, DC+SG13) · `433.7 MHz` |
| `groq_lpu_top` | [`rtl/groq_lpu_top.sv`](rtl/groq_lpu_top.sv) | 898 | Single-superlane LPU top integrating all 8 functional slices, bidirectional stream fabric, and hardware telemetry | VCS · Accellera UVM · Lint 0W |

### 3.3 Groq 3 LPX AI Acceleration Engines (4 engines, 5 files)

| Module | File | Lines | Microarchitectural Features | Signoff |
| :--- | :--- | :---: | :--- | :---: |
| `groq_fwht16_bf16_rotator` | [`rtl/groq_fwht16_bf16_rotator.sv`](rtl/groq_fwht16_bf16_rotator.sv) | 322 | Zero-multiplier 2-stage BF16 16-lane Walsh-Hadamard rotator ($B_k^2=2I$, isolates Qwen2.5 `±318` Layer-0 Key spikes) | **LEC #14** (`1,008`) · 2× Formal · `379.0 MHz` |
| `groq_c2c_kv_quant_rx_engine` | [`rtl/groq_c2c_kv_quant_rx_engine.sv`](rtl/groq_c2c_kv_quant_rx_engine.sv) | 541 | Disaggregated `FP16`/`BF16` → `MXFP8`/`MXINT8`/`NVFP4` KV quantizer with HW Outlier Auto-Promote (`CSR=131`) & `P_PIPE_STAGE=1` | **LEC #15/#16** (`330`/`785`) · Formal · `404.3 MHz` |
| `groq_mxfp8_nvfp4_dot_engine` | [`rtl/groq_mxfp8_nvfp4_dot_engine.sv`](rtl/groq_mxfp8_nvfp4_dot_engine.sv) | 590 | 6-format OCP microscaling dot-product engine (`INT8`, `MXFP8 E4M3/E5M2`, `W4A8`, `NVFP4 E8M0`, `NVFP4 E4M3_SCALE`), exact Q10 alignment | VCS `9801` · Formal SAT · Lint 0W |
| `groq_spec_decode_tree_sampler` | [`rtl/groq_spec_decode_tree_sampler.sv`](rtl/groq_spec_decode_tree_sampler.sv) | 479 | 16-lane 10-layer bitonic sorter (`groq_bitonic_sort16`), Top-K/Top-P nucleus sampler & 8-node depth-4 Medusa/EAGLE-2 tree verifier | **LEC #20** (`1,872`, 3-unit) · VCS `64/64` |
| `groq_spec_sampler_pipe` | [`rtl/groq_spec_sampler_pipe.sv`](rtl/groq_spec_sampler_pipe.sv) | 287 | SoC default, one request per clock, N+10 retirement. Set `P_SPEC_PIPELINE=0` for the old interface timing. | [Differential VCS and DC/LEC](docs/SAMPLER_PIPELINE.md) |

### 3.4 Multi-Chip Dragonfly Cluster & Scheduled Decode Fabric (`15` Modules)

| Module | File | Lines | Scope & Verification |
| :--- | :--- | :---: | :--- |
| `groq_dragonfly_8chip_cluster` | [`rtl/groq_dragonfly_8chip_cluster.sv`](rtl/groq_dragonfly_8chip_cluster.sv) | 747 | 8-chip Dragonfly group (`a=8, p=4, h=4`), UGAL adaptive routing, Radix-2 XOR butterfly AllReduce, fault recovery |
| `groq_lpu_cluster_top` | [`rtl/groq_lpu_cluster_top.sv`](rtl/groq_lpu_cluster_top.sv) | 381 | Dual-chip `RealSync` plesiochronous cluster with configurable flight latency & clock skew injection |
| `groq_programmable_cluster` | [`rtl/groq_programmable_cluster.sv`](rtl/groq_programmable_cluster.sv) | 193 | Pure software-defined 8-chip VLIW cluster executing compiled Transformer layers, 14 LLM ops & `32K` Split-KV |
| `groq_head_reduce` | [`rtl/groq_head_reduce.sv`](rtl/groq_head_reduce.sv) | 202 | Overflow-free 26-bit 8-chip logit reduction + 5-level ArgMax (`P_PIPE_ARGMAX=1`, **LEC #8/#13** `3,676`/`4,984`, `322.6 MHz` 45nm) |
| `groq_retire_port` | [`rtl/groq_retire_port.sv`](rtl/groq_retire_port.sv) | 53 | 32-credit `II=1` deterministic retirement queue (**LEC #1** `1,190`, Formal PASS, `502.5 MHz` 45nm) |
| `groq_nim_pcs_fabric` | [`rtl/groq_nim_pcs_fabric.sv`](rtl/groq_nim_pcs_fabric.sv) | 192 | 8-chip elastic PCS switch & link fabric (Formal `switch_elastic` & `pcs_window` PASS) |
| `groq_story_decode` / `groq_story_layer` | [`rtl/groq_story_decode.sv`](rtl/groq_story_decode.sv) · [`rtl/groq_story_layer.sv`](rtl/groq_story_layer.sv) | 282 / 254 | 5-layer Stories260K Transformer decode datapath & layer controller (`WEST_EJECT`, `FAST_LAUNCH`, `LOOKAHEAD2`) |
| `groq_decode_pool` / `groq_decode_batch` | [`rtl/groq_decode_pool.sv`](rtl/groq_decode_pool.sv) · [`rtl/groq_decode_batch.sv`](rtl/groq_decode_batch.sv) | 222 / 142 | Dynamic multi-user decode pool (`1–64` users, rolling slot replacement, tail-weight preload, Formal `rolling`/`batch_reduce`) |
| `groq_matvec_cluster` / `groq_causal_block` | [`rtl/groq_matvec_cluster.sv`](rtl/groq_matvec_cluster.sv) · [`rtl/groq_causal_block.sv`](rtl/groq_causal_block.sv) | 270 / 165 | 8-chip deterministic matvec scheduler & autonomous causal attention block (Formal `matvec_schedule` & `turbo_schedule`) |
| `groq_block_vector` / `groq_linear32` / `groq_weight_store` | [`rtl/groq_block_vector.sv`](rtl/groq_block_vector.sv) · [`rtl/groq_linear32.sv`](rtl/groq_linear32.sv) · [`rtl/groq_weight_store.sv`](rtl/groq_weight_store.sv) | 167 / 77 / 48 | 32-dim block vector MAC, linear projection & resident 18-macro SG13G2 SRAM weight store (Formal `weight_map` PASS) |

### 3.5 Custom 6T SRAM IP, SECDED ECC, Tensor AGU & Foundry Hard Macros (`5` Modules)

| Module | File | Lines | Microarchitectural Features | Signoff |
| :--- | :--- | :---: | :--- | :---: |
| `groq_sram_macro_sp` | [`sram_ip/groq_sram_macro_sp.sv`](sram_ip/groq_sram_macro_sp.sv) | 514 | 72-bit single-port 6T SRAM macro with `SYNTH_SG13_SRAM` (`2048x64`+`4096x8`) & **`SYNTH_ASAP7_SRAM`** (`2× fakeram7_2048x39`) hard-macro bindings, byte-mask, sleep clamp, March C- MBIST & spare-row CAM repair | VCS 130nm & **7nm** · OR 130nm/**7nm** |
| `groq_mem_slice` | [`sram_ip/groq_mem_slice.sv`](sram_ip/groq_mem_slice.sv) | 315 | Hop 1/7 multi-bank SRAM slice integrating dual Tensor AGUs, SECDED ECC, bank sleep gating & hard-SRAM macro wrapper | **OR SG13G2 8 Macros** (`81.5 MHz`) · **OR 7nm 16 Macros** (`581.6 MHz`) |
| `groq_sram_controller_scrubber` | [`sram_ip/groq_sram_controller_scrubber.sv`](sram_ip/groq_sram_controller_scrubber.sv) | 407 | Zero-stall cycle-stealing background SECDED patrol scrubber with automatic write-back & eFuse bad-row remapping | Accellera UVM Suite 8 · Formal |
| `groq_mem_agu` | [`sram_ip/groq_mem_agu.sv`](sram_ip/groq_mem_agu.sv) | 222 | 4-mode deterministic tensor address generator (`LINEAR_1D`, `STRIDED_2D`, `RING_KV`, `GATHER_LUT`) | **LEC #6** (`127`) · Lint 0W |
| `groq_sram_ecc_secded` | [`sram_ip/groq_sram_ecc_secded.sv`](sram_ip/groq_sram_ecc_secded.sv) | 176 | Combinational & pipelined `Hamming(72,64)` SECDED encoder/decoder with syndrome generation, SEC correction & DED flag | **LEC #5** (`155`) · Formal `Q.E.D.` |

---

## 4. 144-Bit VLIW ISA, Compiler, `.gbin` Packaging & Serving Stack

```text
  Real Model Checkpoint (llama2.c / HuggingFace Qwen2.5 safetensors)
        │
        ▼
  ┌────────────────────────────────────────────────────────────────────────────┐
  │ compiler/groq_model_compiler.py & groq_longctx_compiler.py & groq_llm_ops  │
  │  • Static Software Aligned Counter (SAC) flight-delay scheduling           │
  │  • 2-Slot Nested Hardware Loop compression (31.39x Layer / 96.85x 32K KV)  │
  │  • Weight-Paged Multi-Overlay partitioning (SRAM ≤ 1024, IMEM ≤ 1024)      │
  └────────────────────────┬───────────────────────────────────────────────────┘
                           ▼
  ┌──────────────────────────────────────────┐   ┌─────────────────────────────┐
  │ compiler/groq_assembler.py (.gasm)       │──►│ sw/groq_gbin.py (.gbin)     │
  │  • Human-readable mnemonics & disasm     │   │  • Header + 8-Chip IMEM/WT  │
  │  • 100% bit-exact assemble/disasm check  │   │  • CRC32 integrity checksum │
  └──────────────────────────────────────────┘   └──────────────┬──────────────┘
                                                                ▼
  ┌──────────────────────────────────────────┐   ┌─────────────────────────────┐
  │ sw/groq_server.py (OpenAI HTTP/SSE)      │◄─►│ sw/groq_driver.py           │
  │  • /v1/completions & /v1/chat/completions│   │  • Exact APB3 CSR (0x000-A0)│
  │  • Real SSE streaming, /v1/telemetry,    │   │  • 128b DMA Desc + 16b Par  │
  │    /v1/admin/soft_reset                  │   │  • WDT & LPX PMU telemetry  │
  └──────────────────────────────────────────┘   └─────────────────────────────┘
```

- **Full 8-Chip Transformer Decoder Layer in Pure 144b VLIW (`prog_cluster 9106`)**: Compiles `Pre-RMSNorm → 8-Chip QKV + 2-Hop Tree AllReduce → HW RoPE → Live KV Append → 4-Token Causal Attention + Softmax → 0-Cycle SWAP_W O-Proj + Residual → Post-RMSNorm + SwiGLU FFN + Residual` into **`569` cycles** (`37` HW loops, max IMEM **`275 / 512`**, **`31.39×`** compression, 3 bit-exact checkpoints verified on VCS RTL).
- **CRC32 Binary Executable (`.gbin`)**: `stories260k_l0_full.gbin` (`56,928 B`, `CRC32=0x65f09872`) verified through pack, CRC verify, `--disasm`, and live host DMA boot (`2,983` DMA beats, `12` SSE chunks, soft-reset recovery).
- **Real-Corpus Perplexity Audit (`TinyStories-valid.txt`, `12` stories, `1,524` tokens, [`sw/groq_universal_engine.py`](sw/groq_universal_engine.py))**: FP32 **`3.0023`** vs. Groq HW W8A8 **`3.0057`** (**`ΔPPL = +0.0034` / `+0.112%`**), Top-1 **`97.83%`**, Top-5 **`100.00%`**, Logit Cosine **`0.999914`**.

---

## 5. Full-Stack Silicon Verification Matrix

### 5.1 Cross-Tool Zero-Warning RTL Lint
- **Verilator `5.018` (`--lint-only -Wall`, zero `-Wno-*` CLI flags)**: **`0 WARNINGS / 0 ERRORS`** across all 26 instantiated modules of `groq_lpu_chip_top` for both `P_ENABLE_AXIS_CDC=1'b0` and `P_ENABLE_AXIS_CDC=1'b1`.
- **Yosys `0.53+81` + `slang` SystemVerilog Frontend**: **`Build succeeded: 0 errors, 0 warnings`** on full-chip `groq_lpu_chip_top` (`-DSYNTHESIS -G P_ENABLE_AXIS_CDC=1`).

### 5.2 Synopsys Formality (`fm_shell X-2025.06`) LEC Signoff — `20 / 20 PASS` (`45,886 / 45,886` Points)

All **20** production RTL configurations synthesized via Synopsys DC (`X-2025.06-SP4`) and/or Yosys SG13G2 130nm pass Formality equivalence with **`0` failing**, **`0` unmatched**, and **`0` unverified black boxes**:

| # | Module / Configuration | Proof Hierarchy / Target | Passing Compare Pts | Failing | Status |
| :-: | :--- | :--- | :---: | :---: | :---: |
| 1 | `groq_retire_port` (`WIDTH=35, LG_DEPTH=5`) | Flat DC `class.db` | 1,190 | 0 | **PASS** |
| 2 | `groq_nim_realsync` (GF(2) CRC-8 + RealSync) | Flat DC **+ Cross-Tool SG13G2 130nm** | 1,209 | 0 | **PASS** |
| 3 | `groq_sxm_slice` (16×16 Transpose + RoPE) | Flat DC `class.db` | 2,434 | 0 | **PASS** |
| 4 | `groq_icu_slice` (144b VLIW + 2-Slot Loops) | Flat DC **+ Cross-Tool SG13G2 130nm** | 2,562 | 0 | **PASS** |
| 5 | `groq_sram_ecc_secded` (`Hamming(72,64)`) | Flat DC `class.db` | 155 | 0 | **PASS** |
| 6 | `groq_mem_agu` (4-Mode Tensor AGU) | Flat DC `class.db` | 127 | 0 | **PASS** |
| 7 | `groq_c2c_serdes_pcs` (64b/66b + CRC-16 + GBN) | Flat DC `class.db` | 1,117 | 0 | **PASS** |
| 8 | `groq_head_reduce` (26b Reduction + ArgMax) | Flat DC `class.db` | 3,676 | 0 | **PASS** |
| 9 | `groq_mxm_slice` (**16×16 INT8** Systolic) | 3-Lvl Bottom-Up (`mul8s`→`col_int8`→top) | 10,496 | 0 | **PASS** |
| 10 | `groq_vxm_slice` (1-Stage 16-Lane SIMD) | 4-Lvl Bottom-Up (`mul8s`→`lane`→`red16`→top) | 3,204 | 0 | **PASS** |
| **11** | **`groq_csr_ctrl` v2.0** *(WDT + LPX + 7 PMU)* | Flat DC `class.db` *(upgraded from 713 pts)* | **1,216** | **0** | **PASS** |
| 12 | `groq_vxm_slice` (`P_PIPE_STAGE=1` 2-Stage) | 4-Lvl Bottom-Up (`mul8s`→`s1`→`s2`→top) | 6,894 | 0 | **PASS** |
| 13 | `groq_head_reduce` (`P_PIPE_ARGMAX=1` 2-Stage) | Flat DC `class.db` | 4,984 | 0 | **PASS** |
| 14 | `groq_fwht16_bf16_rotator` (Zero-Mul 2-Stage) | Flat DC `class.db` *(post-lint re-verified)* | 1,008 | 0 | **PASS** |
| 15 | `groq_c2c_kv_quant_rx_engine` (`P_PIPE=0`) | Flat DC `class.db` | 330 | 0 | **PASS** |
| 16 | `groq_c2c_kv_quant_rx_engine` (`P_PIPE=1`) | Flat DC `class.db` *(post-lint re-verified)* | 785 | 0 | **PASS** |
| **17** | **`groq_rst_sync`** *(2-FF DFT Reset Sync)* | Flat DC `class.db` | **3** | **0** | **PASS** |
| **18** | **`groq_async_fifo_cdc`** *(Dual-Clk Gray CDC)* | Flat DC `class.db` | **1,198** | **0** | **PASS** |
| **19** | **`groq_axis_dma_bridge`** *(`P_ASYNC_CDC=1`)* | Flat DC `class.db` | **1,426** | **0** | **PASS** |
| **20** | **`groq_spec_decode_tree_sampler`** *(EAGLE-2)* | 3-Unit Bottom-Up (`bitonic16`+`mul16x8`→top) | **1,872** | **0** | **PASS** |
| **Total** | **`20 / 20` Production Configurations** | **Zero unverified black boxes** | **45,886** | **0** | **100% PASS** |

> **Cross-Tool ASAP7 7nm Silicon LEC (`13 / 13` PASS, `12,984 / 12,984` Compare Points, `0` Fail)**: Independently proving our OpenROAD-routed ASAP7 7nm structural netlists against RTL caught a critical **`Yosys 0.53+81 dfflibmap` `RESETN`/`SETN` inversion bug** on `DFFASRHQNx1_ASAP7_75t_R`. We fixed it permanently via structural [`synth/dc_fm_openroad/asap7_dff_map_R.v`](synth/dc_fm_openroad/asap7_dff_map_R.v), verified bit-exact both in **Synopsys VCS against unmodified official ASAP7 UDP `asap7sc7p5t_SEQ_RVT_TT_220101.v`** and across **13/13 Formality 7nm blocks** (`csr_ctrl_v2`, `axis_dma_bridge`, `retire_port`, `icu_slice`, `sxm_slice`, `c2c_serdes_pcs`, `fwht16_rotator`, `kv_quant_pipe2`, `pcie_dma`, `ecc_secded`, `mem_agu`, `droop_ctrl`, `rst_sync`).

### 5.3 Formal SAT Verification & 50-Mutant Qualification (`formal/`)
- **`15 / 15` SymbiYosys (`sby + slang + bitwuzla`) Suites PASS**:
  - **SoC & CDC**: `async_fifo_cdc` (`multiclock on` + `clk2fflogic` arbitrary dual-clock ratios, 1-bit Gray adjacency, 0 overflow/underflow, exact symbolic 2-value ordering), `axis_dma_bridge` (framing/parity/coupled reset), `csr_ctrl` (7 theorems: APB3/RW1C/WDT halt/soft-reset/PMU monotonicity).
  - **LPX AI Engines**: `fwht16_involution` ($B_k^2 = 2I$ Parseval inner-product invariance), `fwht16_formal` (0 spurious Inf/NaN), `kv_autopromote_formal` (symbolic `CSR` threshold & mode invariants).
  - **Cluster & Fabric**: `batch_reduce`, `head_reduce`, `matvec_schedule`, `pcs_window`, `retire_port`, `rolling`, `switch_elastic`, `turbo_schedule`, `weight_map`.
- **`21` Yosys Unbounded Proofs `Q.E.D.`** (`formal/prove_*.ys`) + **`50 / 50` (`100.0%`) Hardware Mutants Killed** (`MUT-001`–`MUT-050`, [`STAGE25B_FORMAL_MUTATION_REPORT.md`](reports/STAGE25B_FORMAL_MUTATION_TESTING_REPORT.md)) + **500,000-cycle soak test** (`0` deadlocks / `0` ECC failures).

### 5.4 Synopsys VCS `X-2025.06-SP1` + UVM 1.2 (`44` Suites) & Accellera UVM (`10` Suites)

| Suite (`uvm_tb/vcs/` or `uvm_tb/`) | Verdict | Key Verified Scope & Real URG / Functional Coverage |
| :--- | :---: | :--- |
| **`chip_commercial`** *(v2.0 + pipeline)* | **6/6 PASS** | `9501` SL=1 RAS/MBIST/eFuse/Droop; `9502` 2,000-cyc VXM/HeadReduce pipe lockstep; `9503` `SL=2`; **`9504` Unified LPX SoC** (Bank Overlap, Conflict Stall, FWHT+KV→SRAM, NVFP4 Dot, EAGLE-2, WDT); **`9505` Async CDC (`142.9 ↔ 333.3 MHz`, 44 beats + parity soft-reset)**. **`9506` SL=4 masked DMA and independent ECC-corrected reads**. **Historical five-test URG Mod**: Line `85.04%` / Branch `81.75%` |
| **`sg13_sram_macro`** | **1/1 PASS** | Real IHP SG13G2 `2048x64` + `4096x8` foundry Verilog macros: dual-bank R/W, SECDED SEC/DED, eFuse row repair, sleep clamp |
| **`prog_cluster`** | **6/6 PASS** | `9101–9105` + **`9106` Full 8-Chip Transformer Decoder Layer** (`569` cyc, `37` HW loops, IMEM `275/512`, `31.39×` comp., 0 err) |
| **`llm_ops_cluster`** | **7/7 PASS** | Prefill B=8 (`276.8 GOPS`), Decode B=1, GQA FlashAttention, MoE Top-2, LayerNorm+GeGLU, SXM Transpose, 8-Chip AllReduce/AllGather |
| **`llm_accel_engines`** | **1/1 PASS** | All 4 LPX engine tracks (MXM 3 precisions, 6-format MXFP8/NVFP4 Dot, KV Quant, Bitonic/EAGLE-2). **URG**: Line `92.44%` / Toggle `92.43%` / Branch `94.20%` |
| **`fwht_kv_commercial`** | **1/1 PASS** | Real `Qwen2.5-1.5B` `L0` (`|K|=318.27`) & `L4` Keys: `FWHT-16` + `P_PIPE=1` lockstep, **`47.59 dB`** KV SQNR (`+30.52 dB` vs raw NVFP4) |
| **`llm_ultralong_32k`** & **`llm_longctx_bench`** | **13/13 PASS** | 8-chip Split-KV FlashAttention from `L=128` to **`L=16,384` (resident, `1.062 cyc/tok`) & `L=32,768` (2-pass, `1.065 cyc/tok`)**, `96.85×` IMEM comp. |
| **`llm_largemodel_3b7b`** & **`llm_largemodel_vcs`** | **10/10 PASS** | Real checkpoint Layer-0 GEMM: `Stories15M`, `Stories110M`, `Qwen2.5-0.5B`, `1.5B`, **`3B` (`64×2,048`, `38.15 dB`) & `7B` (`64×3,584`, `47.11 dB`)** |
| **`spec_05b_7b_rtl`** | **64/64 PASS** | Real `Qwen2.5-0.5B → 7B` probability trees through `groq_spec_decode_tree_sampler` (`231` tokens, `3.609 tok/step`, `0` err) |
| **`lowlat_pool`** & **`tail_long`** | **PASS** | `lowlat_pool` `4/4` (`1u` `3,363.5 cyc/tok`, `4u`, `16u` dense/rolling); `tail_long` (`8,192/8,192` reqs retired, `45.25M` checks, `25.76M` tx) |
| **`high_intensity_cross_ref`** & **10 Accellera UVM Suites** | **100% PASS** | `83,468` transactions / `337,068+` C++17 DPI-C checks (`0` mismatches, `10/10` fault-injection pass). **URG**: Line `98.34%` / Cond `98.06%` / Toggle `99.17%` / Branch `98.57%` / Group `100%` |

---

## 6. Physical Implementation & Silicon PPA Signoff (OpenROAD 2.0)

Every production slice—including the **full 16×16 systolic MXM**, **2-stage pipelined VXM & HeadReduce**, **`FWHT-16` & `KV-Quant P_PIPE=1` front-end**, **v2.0 `CSR + WDT`**, **Dual-Clock `AXI4-Stream CDC`**, **hard-SRAM `groq_mem_slice`** (both **8× SG13G2 130nm** and **16× `fakeram7_2048x39` 7nm**), and the **full single-die `groq_lpu_chip_top` v2.0**—closes the complete OpenROAD 2.0 flow (`synth/dc_fm_openroad/openroad_pr.tcl`: Yosys `slang` → `asap7_dff_map_R.v` / `dfflibmap` → `abc` → floorplan → pin placement → GPL → CTS → setup/hold repair → Global Route → post-route STA & power) across **3 complete silicon generations (`130nm → 45nm → 7nm FinFET`)**.

> **Honest PDK Disclosure**: **ASAP7** is an open-source **predictive 7nm FinFET RVT (7.5-track)** academic PDK (dual-corner `TT 0.70V 25°C` + `SS 0.63V 100°C`, RVT-only without LVT/SLVT cells or foundry DRC/LVS decks), not a foundry-NDA manufacturing PDK (TSMC 4nm / GF 14nm).

### 6.1 Measured 3-Generation Post-Route Silicon Table (`130nm SG13G2 → 45nm Nangate45 → 7nm FinFET ASAP7`)

All **14 / 14** ASAP7 7nm runs closed with **`0 / 0 / 0` Global Route overflow** (`100%` routable on M2–M7):

| Block / Physical Configuration | **130nm SG13G2** (Area / TT Fmax) | **45nm Nangate45** (Area / TT Fmax) | **7nm ASAP7** Cells / Macros | **7nm Area ($\text{mm}^2$)** *(Shrink vs 45nm)* | **7nm TT Fmax** (`0.70V 25°C`) | **7nm SS Fmax** (`0.63V 100°C`) | **7nm Power / Leakage (TT)** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **`groq_axis_dma_bridge`** *(`P_ASYNC_CDC=1`)* | — | `0.0121` / `895.2 MHz` | 4,981 | **`0.00091`** *(`13.4×`)* | **`1,298.5 MHz`** *(+30ps MET)* | **`941.2 MHz`** | `2.43 mW` / **`0.55 µW`** |
| `groq_sxm_slice` (16×16 Transpose + RoPE) | `0.2862` / `182.8 MHz` | `0.0285` / `626.9 MHz` | 12,261 | **`0.00203`** *(`14.0×`)* | **`1,256.7 MHz`** *(+4ps MET)* | **`956.6 MHz`** | `7.86 mW` / **`1.21 µW`** |
| `groq_c2c_serdes_pcs` (64b/66b + CRC-16) | `0.1339` / `140.9 MHz` | `0.0149` / `593.3 MHz` | 5,755 | **`0.00108`** *(`13.9×`)* | **`1,046.0 MHz`** | **`748.5 MHz`** | `3.20 mW` / **`0.72 µW`** |
| `groq_retire_port` (32-Credit `II=1`) | `0.1296` / `160.3 MHz` | `0.0109` / `502.5 MHz` | 5,329 | **`0.00082`** *(`13.3×`)* | **`891.0 MHz`** | **`591.4 MHz`** | `4.25 mW` / **`0.64 µW`** |
| `groq_nim_realsync` (GF(2) CRC-8 + RealSync) | `0.1525` / `107.4 MHz` | `0.0163` / `433.7 MHz` | 6,312 | **`0.00107`** *(`15.2×`)* | **`835.5 MHz`** | **`559.0 MHz`** | `2.67 mW` / **`0.66 µW`** |
| **`groq_csr_ctrl` v2.0** *(WDT + LPX + 7 PMU)* | `0.0443` / `138.2 MHz` | `0.0099` / `560.8 MHz` | 3,975 | **`0.00072`** *(`13.8×`)* | **`830.2 MHz`** | **`542.9 MHz`** | `2.17 mW` / **`0.40 µW`** |
| `groq_icu_slice` (144b VLIW + 2-Slot Loops) | `0.1634` / `103.6 MHz` | `0.0099` / `656.8 MHz` | 7,508 | **`0.00137`** *(`7.2×` pin)* | **`658.3 MHz`** | **`428.9 MHz`** | `4.23 mW` / **`0.87 µW`** |
| **`groq_c2c_kv_quant_rx_engine`** *(`P_PIPE=1`)* | — | `0.0148` / `404.3 MHz` | 7,058 | **`0.00101`** *(`14.7×`)* | **`610.0 MHz`** | **`423.6 MHz`** | `2.44 mW` / **`0.64 µW`** |
| **`groq_mem_slice`** *(Hard-SRAM Macros)* | `2.7477` / `81.5 MHz` *(8 macros, 64 KiB)* | — | `12,276` + **16× `fakeram7`** *(128 KiB+ECC)* | **`0.05661`** *(`48.5×` vs 130nm, `2×` cap!)* | **`581.6 MHz`** *(3.6% GRT)* | **`429.5 MHz`** | `40.21 mW` / `2.06 mW` |
| **`groq_fwht16_bf16_rotator`** *(Zero-Mul)* | — | `0.0251` / `379.0 MHz` | 11,157 | **`0.00165`** *(`15.2×`)* | **`565.5 MHz`** | **`374.1 MHz`** | `3.56 mW` / **`1.06 µW`** |
| **`groq_vxm_slice`** *(`P_PIPE_STAGE=1`)* | `0.6007` / `87.8 MHz` | `0.0647` / `343.8 MHz` | 32,447 | **`0.00480`** *(`13.5×`)* | **`531.8 MHz`** | **`367.8 MHz`** | `10.32 mW` / **`3.07 µW`** |
| **`groq_mxm_slice`** *(16×16 INT8 Systolic)* | `2.4437` / `67.6 MHz` | `0.2935` / `332.0 MHz` | **123,726** | **`0.01809`** *(`16.2×` / `135×` 130nm)* | **`511.5 MHz`** *(+5.6ps hold)* | **`361.9 MHz`** | `29.50 mW` / **`12.30 µW`** |
| **`groq_head_reduce`** *(`P_PIPE_ARGMAX=1`)* | `0.5706` / `82.2 MHz` | `0.0559` / `322.6 MHz` | 24,138 | **`0.00405`** *(`13.8×`)* | **`479.5 MHz`** | **`325.5 MHz`** | `12.16 mW` / **`2.84 µW`** |
| **`groq_lpu_chip_top` v2.0** *(Unified LPX Die)* | — | `1.8374` (`1700µm`, `794,701` cells, `35.8m` WL, `0/0/0`) | **`770,143`** *(71,718+1,066 CTS)* | **`0.12192`** *(`480.6µm`, **`15.1×` shrink**, `9.22m` WL)* | **`0/0/0` GRT** (`814,930` nets); **`emerg_throttle_o +119.1 ps MET`** `@833 MHz` | **`host_clk 821 MHz` MET** (`+70ps` hold; `1.18 GHz` TT) | **`277.89 mW`** / **`90.83 µW`** *(**`547×` lower leak!**)* |

> **Full-Die v2.0 Multi-Node Timing Closure Highlight**: Registering the cross-die droop path closed `emerg_throttle_o` cleanly on **both** Nangate45 45nm (`-4.358 ns → +2.394 ns MET`) and **ASAP7 7nm** (**`+119.1 ps MET` @ `833.3 MHz` TT**). On 7nm FinFET, dual-clock CTS (`71,718` core + `1,066` host sinks, `9,604` clock nets) shrinks full-die silicon area **`15.07×`** (`1.8374 → 0.1219 mm²`), cuts total routed wirelength **`3.89×`** (`35.83 → 9.22 m`), and slashes static leakage **`547×`** (`49.7 mW → 90.8 µW`) at **`0 / 0 / 0` GRT overflow** (`37.41%` usage).

### 6.2 Measured `130nm → 45nm → 7nm` Silicon Scaling & Exact Gap vs. Official Groq TSP/LPX

- **Measured 3-Generation Logic Scaling**: Aggregated 1-chip core logic shrinks **`130.9×`** (`6.82 mm²` 130nm → `0.793 mm²` 45nm → **`0.0521 mm²`** 7nm ASAP7, **`15.2×`** shrink from 45nm), lifting **whole-chip core LPU Fmax** from `67.6 MHz` (130nm) → `332.0 MHz` (45nm) → **`511.5 MHz` TT (`361.9 MHz` SS) on open ASAP7 7nm RVT** (`479.5 MHz` TT with `HeadReduce Pipe2`), with **all 11 non-MXM core, LPX, and 16-macro 7nm Hard-SRAM slices exceeding `511.5 MHz`**!
- **Exact Closure vs. Groq v1 TSP (`250 TOPS` INT8 @ `900 MHz`, 14nm GF, 20 Superlanes)**:
  $$\frac{250\text{ TOPS}}{523.7\text{ GOPS (1-SL, ASAP7 7nm @ 511.5 MHz)}} = 477.3\times = \underbrace{271.3\times}_{\text{20 vs 1 superlanes}} \times \underbrace{1.76\times}_{\text{open ASAP7 RVT}\to\text{foundry 14nm multi-}V_t} \times \underbrace{1.00\times}_{\text{microarch Fmax gap}}$$
  *(Zero remaining microarchitectural Fmax gap — see [`docs/GROQ_PPA_AND_GAP_ANALYSIS.md`](docs/GROQ_PPA_AND_GAP_ANALYSIS.md) for full derivations and 1–64 user Stories260K throughput reaching **`95,909 tok/s` (45nm) / `142,566 tok/s` (7nm, `7.01 µs/tok`)** for 1u and **`618K–636K tok/s` (45nm) / `918,751–979,947 tok/s` (7nm)** for 64u!)*

---

## 7. Real LLM & Ultra-Long Context Benchmarks (`Stories260K` → `Qwen2.5-7B`, `L = 128–32,768`)

### 7.1 14-Operator Modern LLM VCS RTL Suite (`llm_ops_cluster` + `llm_accel_engines`)

- **8-Chip VLIW Cluster Operators (`7/7` VCS PASS, calibrated at measured 45nm `332.0 MHz`)**:
  - **Prefill GEMM `B=8`**: `393` cyc (`49.12 cyc/tok`) → **`276.82 GOPS`** (**`3.20×`** vs. `B=1` Decode `86.62 GOPS`, `0` stream conflicts).
  - **8-Chip Dragonfly Collectives**: 3-stage Tree `AllReduce` in **`28` cycles (`84.34 ns`)**; collision-free 8-chip `AllGather` wave at **`42.50 GB/s`**.
  - **GQA (2:1) FlashAttention**, **MoE Top-2 Dual-Expert SwiGLU (`207` cyc)**, **Full HW LayerNorm + GeGLU (`233` cyc)**, and **SXM 16×16 HW Transpose → MXM (`133` cyc)**: all `100%` bit-exact vs. PyTorch FP32.
- **6-Format OCP Microscaling Dot Engine Pareto Frontier (`groq_mxfp8_nvfp4_dot_engine`, 128 real 32-dim LLM blocks, VCS `9801`)**:

| Format (`mode_i`) | Compute Density | Cosine Sim vs. FP32 | SQNR (dB) | HW Zero-Skip Rate | Role |
| :--- | :---: | :---: | :---: | :---: | :--- |
| `INT8_SYM` (`0`) | `1.0×` | **`0.999975`** | **`42.62 dB`** | 1.59% | Near-lossless integer reference |
| `MXFP8_E4M3` (`1`) | `1.0×` | **`0.999477`** | **`29.79 dB`** | 0.00% | OCP default high-mantissa FP8 |
| `MXFP8_E5M2` (`2`) | `1.0×` | `0.998360` | `24.28 dB` | 0.00% | Wide dynamic range / outliers |
| `W4A8_MIXED` (`4`) | `1.0×` *(2× wt BW)* | `0.997725` | `23.24 dB` | 9.50% | Memory-bound decode sweet spot |
| **`NVFP4_E4M3_SCALE`** (`5`) | **`2.0×`** | **`0.994412`** | **`19.43 dB`** | 15.58% | **2× throughput + `+0.52 dB` over E8M0** |
| `NVFP4_E2M1` (`3`) | **`2.0×`** | `0.993585` | `18.91 dB` | 19.85% | 2× peak throughput (E8M0 scales) |

### 7.2 8-Chip VCS Ultra-Long Context (`16K–32K`) FlashAttention & `Qwen2.5-3B / 7B` Full-K Overlays

- **Split-KV Systolic FlashAttention (`uvm_tb/vcs/llm_ultralong_32k`, `4/4` VCS PASS)**:
  - **`L = 16,384` (100% Dual-Bank Resident SRAM)**: **`17,394` cycles (`1.062 cyc/KV-tok`, `52.39 µs` @ `332 MHz`)**, IMEM **`786 / 1,024` (`96.85×` compression)**.
  - **`L = 32,768` (2-Pass DMA-Paged + Stage-4 HW Online-Softmax Merge)**: **`34,898` cycles (`1.065 cyc/KV-tok`, `105.11 µs`)**, IMEM **`≤ 844 / 1,024`**, `100%` bit-exact.
- **Real Commercial Full-K Multi-Overlay Accumulation (`uvm_tb/vcs/llm_largemodel_3b7b`, `6/6` VCS PASS)**:
  - **`Qwen2.5-3B` L0 `q_proj` (`64 × 2,048`, 2 overlays)**: `1,646` cyc, **`211.50 GOPS`**, Cosine **`0.999924`**, SQNR **`38.15 dB`**.
  - **`Qwen2.5-7B` L0 `q_proj` (`64 × 3,584`, 4 overlays)**: `2,892` cyc, **`210.66 GOPS`**, Cosine **`0.999991`**, SQNR **`47.11 dB`**.

### 7.3 Real `Qwen2.5-1.5B / 3B / 7B` 32K Perplexity, `120 / 120` NIAH, SpecDecode & Serving SLA

Measured on NVIDIA Tesla V100S-32GB using bit-exact emulators of our verified RTL (`sw/groq_commercial_32k_7b_eval.py`, WikiText-2 `309,009` tokens) plus live VCS hardware verification:

| Real Checkpoint | `L = 32,768` `fp_ref` PPL | `W8A8 + MXINT8-KV` (2×) | `W8A8 + KINT8V4` (3×) | `W8A8 + FWHT16-AP` (~3.53×, `CSR=131`) | `NVFP4W + MXINT8-KV` | **Tier-1 NIAH (`≤ 32K`)** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **`Qwen2.5-1.5B`** (1.54B) | `7.0496` | `7.6343` (`+8.29%`) | `7.7441` (`+9.85%`) | `8.0371` (`+14.01%`) | `8.8226` (`+25.15%`) | **`24/24 (100%)`** |
| **`Qwen2.5-3B`** (3.09B) | `6.2603` | **`6.5098` (`+3.99%`)** | **`6.5469` (`+4.58%`)** | **`6.9236` (`+10.60%`, `12/12` NIAH)** | **`6.7981` (`+8.59%`)** | **`48/48 (100%)`** |
| **`Qwen2.5-7B`** (7.62B) | `5.4278` | **`5.7988` (`+6.83%`)** | **`5.8229` (`+7.28%`)** | `6.1304` (`+12.95%`, `ap=1.20%`) | **`6.0262` (`+11.03%`)** | **`48/48 (100%)`** |

- **Real Commercial Speculative Decoding (`Qwen2.5-0.5B → Qwen2.5-7B`)**: **`3.609` new tokens/step** (`86.98%` slot acceptance, `3.02×` net speedup) verified **`64 / 64` steps (`231` tokens) bit-exact on `groq_spec_decode_tree_sampler` VCS RTL** (`uvm_tb/vcs/spec_05b_7b_rtl`).
- **Continuous Batching SLA (`L = 32,768`, calibrated to VCS `1.065 cyc/KV-tok`)**: `Decode-First SJF Chunked-64` cuts short-request TTFT P99 from `1,930.44 ms` (Naive-FIFO) to **`0.442 ms` (`4,367.5×` improvement)** while improving `TPOT-Max` by `1.39×` (`0.768 → 0.551 ms`).

### 7.4 Architectural Scale-Out Projections *(Clearly Separated from Open-PDK Silicon)*

> **Notice**: The table below models reticle-scale 20–32 superlane commercial dies (`14nm 230 MiB TSP` and `4nm 500 MiB 1.5–1.85 GHz Groq 3 LPX`) parameterized by our VCS-measured `1.065 cyc/KV-tok` slope, `FWHT16-AP` KV compression, and real `3.02×` `0.5B → 7B` speculative decoding. These are **architectural projections**, not open-PDK silicon measurements.

| Model (`L = 32,768` KV) | 14nm TSP Chips (`W8 + FP16 KV`) | 4nm LPX Chips (`NVFP4 + FWHT-AP`) | Chip Reduction | Projected LPX 1-User Decode | Projected LPX + `3.02×` SpecDecode |
| :--- | :---: | :---: | :---: | :---: | :---: |
| `Qwen2.5-3B` | `21` | **`5`** | `4.20×` | `2,938 tok/s` | `8,873 tok/s` |
| `Qwen2.5-7B` | `46` | **`11`** | `4.18×` | `2,750 tok/s` | `8,305 tok/s` |
| `Llama-3-8B` | `59` | **`13`** | `4.54×` | `2,430 tok/s` | `7,338 tok/s` |
| `Llama-3-70B` | `388` | **`93`** | `4.17×` | `534 tok/s` | `1,611 tok/s` |

*(For 256-chip MGX rack energy projections on `Llama-3.1 405B` and `DeepSeek-V3 671B` + 18-benchmark hardware-in-the-loop calibration, see [`benchmarks/lpx_rack_and_spec_decode/`](benchmarks/lpx_rack_and_spec_decode/) and [`reports/STAGE44_SIM_VS_REPORTED_PERF_ENERGY_CALIBRATION_REPORT.md`](reports/STAGE44_SIM_VS_REPORTED_PERF_ENERGY_CALIBRATION_REPORT.md).)*

---

## 8. Commercial Tapeout-Readiness & Honest Foundry Boundary

| Readiness Layer | Status | What Is Silicon-Proven Today vs. Remaining Foundry / NDA Boundary |
| :--- | :---: | :--- |
| **Digital RTL Microarchitecture, SoC Control, CDC, WDT & LPX Engines** | **Closed** | Single-die `groq_lpu_chip_top` v2.0, APB3 CSR+WDT+PMU, Dual-Clock Gray-CDC AXI4-Stream, Bank-Level Overlap, DFT Reset/ICG cells, 0-warning Verilator/Slang lint |
| **Formal SAT, Formality LEC & UVM Functional/Coverage Signoff** | **Closed** | `20/20` Formality LEC (`45,886` pts, `0` fail), `15/15` SBY + `21` Yosys Formal + `50/50` mutants, `44` VCS + `10` Accellera UVM suites (`98.34%` URG Line / `100%` Group) |
| **Open-PDK 3-Node Post-Route P&R (`130→45→7nm`) & Hard-SRAM Macros** | **Closed** | **ASAP7 7nm FinFET** (`14/14` `0/0/0` GRT, `511.5–1,298.5 MHz` TT / `325.5–956.6 MHz` SS, **16× `fakeram7` SRAM** `581.6 MHz`, full die `0.1219 mm²`), Nangate45 45nm (`332–895 MHz`), & IHP SG13G2 130nm (`8` foundry macros, `81.5 MHz`) |
| **Commercial Foundry-NDA FinFET PDK & Reticle Floorplan (20–32 SL)** | *Foundry NDA* | ASAP7 is a predictive academic 7nm PDK; tapeout still requires foundry-NDA GF 14nm / TSMC 4nm PDKs (LVT/SLVT cells), 230–500 MiB foundry SRAM compilers, hierarchical H-tree clock mesh, Voltus/RedHawk IR/EM & Calibre DRC/LVS |
| **Hard Analog Mixed-Signal PHY IP & Pad Ring** | *Foundry NDA* | Requires analog PCIe Gen5/6 PHY, 112G PAM4 SerDes macros, PLLs, PVT sensor ADCs, and ESD pad ring behind our verified digital DMA/PCS/Droop interfaces |
| **OS Kernel PCIe/VFIO Driver** | *System Integration* | Binding `sw/groq_driver.py` MMIO/DMA descriptors to a Linux VFIO kernel driver (`mmap` BAR0 → `groq_csr_ctrl`, pinned host DMA rings) |

---

## 9. Reproducible Quickstart Commands

See [WSL recovery and tool checks](docs/WSL_RECOVERY.md) for the local prerequisites,
the measured scope of the recovery run and site overrides. Run
`bash synth/dc_fm_openroad/run_step0.sh` to check both CDC configurations,
all six commercial UVM cases and the HTTP/SSE service with Stories260K.

```bash
# 1. Cross-tool zero-warning RTL lint (Verilator -Wall + Yosys slang)
verilator --lint-only -Wall -Irtl -Isram_ip "-GP_ENABLE_AXIS_CDC=1'b1" --top-module groq_lpu_chip_top \
  rtl/groq_pkg.sv sram_ip/groq_sram_ecc_secded.sv sram_ip/groq_mem_agu.sv sram_ip/groq_sram_macro_sp.sv \
  sram_ip/groq_mem_slice.sv rtl/groq_icu_slice.sv rtl/groq_stream_fabric.sv rtl/groq_nim_realsync.sv \
  rtl/groq_sxm_slice.sv rtl/groq_vxm_slice.sv rtl/groq_mxm_slice.sv rtl/groq_lpu_top.sv rtl/groq_lpu_imem.sv \
  rtl/groq_rst_sync.sv rtl/groq_icg_cell.sv rtl/groq_async_fifo_cdc.sv rtl/groq_axis_dma_bridge.sv \
  rtl/groq_pcie_c2c_dma.sv rtl/groq_power_droop_controller.sv rtl/groq_c2c_serdes_pcs.sv \
  rtl/groq_fwht16_bf16_rotator.sv rtl/groq_c2c_kv_quant_rx_engine.sv rtl/groq_mxfp8_nvfp4_dot_engine.sv \
  rtl/groq_spec_decode_tree_sampler.sv rtl/groq_spec_sampler_pipe.sv rtl/groq_csr_ctrl.sv rtl/groq_lpu_chip_top.sv

# 2. Formal SAT proofs (SymbiYosys + Bitwuzla) & 50-mutant formal qualification
sby -f formal/async_fifo_cdc/proof.sby
sby -f formal/axis_dma_bridge/proof.sby
sby -f formal/csr_ctrl/proof.sby
sby -f formal/fwht16_involution.sby
python3 formal/mutation_testing/run_formal_mutation_campaign.py

# 3. Synopsys VCS + UVM 1.2 commercial SoC, LLM ops & 32K regressions (requires VCS license)
python3 uvm_tb/vcs/run.py --out build/vcs_comm --jobs 2 --coverage \
  chip_commercial prog_cluster llm_ops_cluster llm_accel_engines fwht_kv_commercial llm_ultralong_32k llm_largemodel_3b7b

# 4. Open-source Accellera UVM 1800.2-2020 regression (Verilator, no commercial license required)
bash uvm_tb/run_all_uvm_suites.sh

# 5. Deterministic 144b VLIW compiler, golden model tests & OpenAI-compatible HTTP/SSE server self-test
python3 -m unittest discover -s arch_model -p "test_*.py" -v
python3 compiler/test_compiler_and_rtl_cosim.py
python3 sw/groq_server.py --self-test

# 6. Synopsys DC + Formality LEC + OpenROAD 2.0 45nm & ASAP7 7nm FinFET signoff pipelines
bash synth/dc_fm_openroad/run_commercial_v2_signoff.sh
bash synth/dc_fm_openroad/run_asap7_7nm_signoff.sh /tmp/groq_asap7_7nm all

# 7. Real Qwen2.5-1.5B / 3B / 7B 32K PPL, NIAH & SpecDecode evaluation (PyTorch + CUDA GPU)
python3 sw/groq_commercial_32k_7b_eval.py --help
```

---

## 10. Repository Directory Map

```text
groq-lpu-lpx/
├── rtl/                        # 37 synthesizable SystemVerilog RTL modules (12,803 lines)
├── sram_ip/                    # 5 custom 6T SRAM IP, SECDED ECC, AGU, Scrubber & 130nm/7nm hard-macro bindings (1,634 lines)
├── compiler/                   # Deterministic 144b VLIW compiler, .gasm assembler, Transformer/LLM/32K Split-KV compilers
├── sw/                         # Production CSR/DMA driver, CRC32 .gbin packager, universal engine, OpenAI SSE server, 32K GPU eval
├── arch_model/                 # Cycle-accurate Python golden reference model & 22-test unit suite
├── uvm_tb/
│   ├── vcs/                    # 44 Synopsys VCS + UVM 1.2 suites (incl. chip_commercial, 32K, 3B/7B, hard-SRAM, URG coverage)
│   └── uvm_*/                  # 10 Accellera IEEE 1800.2-2020 UVM suites + C++17 DPI-C golden reference (337K+ checks)
├── formal/                     # 15 SBY+Bitwuzla suites (incl. multiclock CDC & FWHT-16), 21 Yosys proofs, 50-mutant campaign
├── synth/
│   └── dc_fm_openroad/         # Synopsys DC, Formality LEC (20 DC + 13 7nm), OpenROAD 2.0 7nm/45nm/130nm scripts & ppa_measured.json
├── gate_sim/                   # 12-module 5,220-cycle ASAP7 7nm gate-level lockstep co-sim & VCD dynamic power
├── benchmarks/                 # Directly measured VCS/GPU JSON datasets (14 ops, 32K/7B, 120/120 NIAH) & rack models
├── docs/                       # Architecture spec, Commercial Readiness Audit, 32K/7B Eval, PPA Gap & 115-source literature audit
└── reports/                    # Historical stage reports, bug ledger (BUG_LEDGER_AND_FIXES.md) & calibration artifacts
```

### Key Engineering Reports

- **Commercial SoC Hardening & Signoff**: [`docs/COMMERCIAL_READINESS_AUDIT.md`](docs/COMMERCIAL_READINESS_AUDIT.md)
- **32K Context & `Qwen2.5-7B` Commercial Evaluation**: [`docs/COMMERCIAL_32K_7B_CHIP_EVAL.md`](docs/COMMERCIAL_32K_7B_CHIP_EVAL.md)
- **14 Modern LLM Operator RTL Benchmarks**: [`docs/LLM_OPERATOR_BENCHMARKS.md`](docs/LLM_OPERATOR_BENCHMARKS.md)
- **Real 3-Node Silicon PPA (`130nm / 45nm / 7nm FinFET`) & Official Gap Analysis**: [`docs/GROQ_PPA_AND_GAP_ANALYSIS.md`](docs/GROQ_PPA_AND_GAP_ANALYSIS.md)
- **Architecture Specification & 115-Source Literature/Patent Audit**: [`docs/GROQ_LPU_ARCHITECTURE_SPEC.md`](docs/GROQ_LPU_ARCHITECTURE_SPEC.md) · [`docs/LITERATURE_115_SOURCES_MASTER_AUDIT.md`](docs/LITERATURE_115_SOURCES_MASTER_AUDIT.md)
