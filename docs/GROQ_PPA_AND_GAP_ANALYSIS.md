# Groq LPU / TSP / LPX reproduction — physical estimates, module equivalence and architecture gaps

> [ASAP7 RAM audit](ASAP7_SRAM_MASKS.md) found identical TT and nominally slow SRAM tables. The [reduced full-chip map](SRAM_MARCH_RETENTION.md#full-chip-comparison-before-placement) uses FF storage. All seven of its directed setup searches still fail in both corners.

> [Standalone sampler](SAMPLER_PIPELINE.md) meets setup, hold, max slew and capacitance at 1200 ps on predictive ASAP7. TT setup/hold +337.9862/+33.4796 ps, SS +7.2703/+20.0795 ps.
>
> [PC and activation fanout](CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout) on predictive ASAP7 M2–M9 has zero global-route overflow, hold, slew and capacitance violations at both corners. Core hold +24.6089/+32.0837 ps TT/SS. **Core setup remains open** at −2306.9355/−3702.1133 ps for 1200 ps. Host timing passes at 2400 ps. Older chip measurements below use different physical configurations.

> **Scope**. Sections 1–3 summarize historical tool runs and projections for several RTL configurations. Section 4 compares the reduced `e5565ee` top with published designs. Module proofs and frequency estimates do not establish chip-level equivalence or timing closure. The historical runs used the following tools on `rgsver` (`node02`).
> - **Synopsys Design Compiler (`dc_shell` X-2025.06-SP4)** (`class.db` reference library)
> - **Synopsys Formality (`fm_shell` X-2025.06)**: **`20 / 20` DC module configurations (`45,886 / 45,886` compare points, `0` fail)** **+** **`13 / 13` Cross-Tool ASAP7 predictive gate netlists (`12,984 / 12,984` compare points, `0` fail)** + **VCS official unmodified ASAP7 UDP Gate-Level Sim PASS**
> - **Yosys `0.53+81` + `slang` + OpenROAD `2.0` + OpenSTA `2.6.0`** with **three library platforms**:
>   1. **IHP SG13G2 130nm** (`typ_1p20V_25C` + `slow_1p08V_125C`, incl. **8 foundry hard-SRAM macros** wired through `groq_mem_slice`)
>   2. **Nangate45 45nm** (`typical`, incl. full unified commercial single-die `groq_lpu_chip_top` v2.0, `794,701` cells, `0/0/0` GRT overflow)
>   3. **ASAP7 7nm FinFET RVT** *(open-source predictive 7nm academic PDK — NOT a foundry-NDA manufacturing PDK)* (`TT 0.70V 25°C` + `SS 0.63V 100°C`, incl. **14/14 zero-overflow blocks**: **16× `fakeram7_2048x39` modeled macros in `groq_mem_slice`**, **16×16 `groq_mxm_slice`**, and **full single-die `groq_lpu_chip_top` v2.0** `770,143` cells, `0.1219 mm²`)
> - **Synopsys VCS `X-2025.06-SP1` + UVM 1.2 + URG Coverage** & **Yosys/Bitwuzla Formal (`15/15` SBY + `21` Yosys proofs + `50/50` mutants)**
> - See [COMMERCIAL_READINESS_AUDIT.md](COMMERCIAL_READINESS_AUDIT.md) for the complete v1.0 + v2.0 + ASAP7 7nm closure matrix.

---

## 1. Synopsys DC Synthesis & 10/10 Formality Formal Equivalence Signoff

All **10/10** upgraded core modules were synthesized in `dc_shell X-2025.06-SP4` (`synth/dc_fm_openroad/dc_synth.tcl`) and formally proven equivalent in `fm_shell X-2025.06` (`synth/dc_fm_openroad/fm_equiv.tcl`). Wide multiplier/SIMD datapaths (`groq_mxm_slice`, `groq_vxm_slice`) use standard ASIC **bottom-up multi-level hierarchical verification** (`mul8s` → `lane`/`col`/`reduce16` → top), where every sub-module is independently proven 100% gate-equivalent before being composed into its parent.

| # | Module | Upgrade / RTL Architecture | DC Cell Area (`class.db`) | Formality Proof Method | Formality Status (`fm_shell`) | Passing / Failing Points |
| :-: | :--- | :--- | :---: | :--- | :---: | :---: |
| 1 | `groq_retire_port` | `WIDTH=35, LG_DEPTH=5` (32-credit `II=1`) | 13,328 | Flat DC `class.db` | **PASS (`Verification SUCCEEDED`)** | **1,190 / 0** (45P + 1,145FF) |
| 2 | `groq_nim_realsync` | Parallel GF(2) XOR-tree CRC-8 + shared TX CRC + RealSync | 23,293 (-12.2%) | Flat DC **+ Cross-Tool SG13G2 130nm** | **PASS (`Verification SUCCEEDED`)** | **1,209 / 0** (324P + 885FF) |
| 3 | `groq_sxm_slice` | Hop 2 16-lane spatial permuter / transpose | 43,216 | Flat DC `class.db` | **PASS (`Verification SUCCEEDED`)** | **2,434 / 0** (257P + 2,177FF) |
| 4 | `groq_icu_slice` | Hop 5 8-slice 144b VLIW ICU + 2-slot HW loops + RealSync | 25,138 | Flat DC **+ Cross-Tool SG13G2 130nm** | **PASS (`Verification SUCCEEDED`)** | **2,562 / 0** (1,610P + 952FF) |
| 5 | `groq_sram_ecc_secded` | Dual Hamming(72,64) SECDED ECC | 1,164 | Flat DC `class.db` | **PASS (`Verification SUCCEEDED`)** | **155 / 0** (155P) |
| 6 | `groq_mem_agu` | 2D strided deterministic SRAM AGU | 2,143 | Flat DC `class.db` | **PASS (`Verification SUCCEEDED`)** | **127 / 0** (34P + 93FF) |
| 7 | `groq_c2c_serdes_pcs` | 64b/66b PCS + parallel GF(2) LFSR/CRC-16 + 4-entry GBN | 19,633 (-2.5%) | Flat DC `class.db` | **PASS (`Verification SUCCEEDED`)** | **1,117 / 0** (493P + 624FF) |
| 8 | `groq_head_reduce` | Exact 26-bit signed 8-chip reduction + 5-level ArgMax | 65,704 (-24.7%) | Flat DC `class.db` | **PASS (`Verification SUCCEEDED`)** | **3,676 / 0** (1,054P + 2,622FF) |
| 9 | `groq_mxm_slice` (**16×16**) | Full 16×16 INT8 systolic array (`P_ENABLE_FP8/16=0`), 4-lvl tree | 291,477 | 3-Lvl Bottom-Up (`mul8s`→`col_int8`→top) | **PASS (`Verification SUCCEEDED`)** | **10,496 / 0** (16 + 276 + 10,204) |
| 10 | `groq_vxm_slice` (1-stage) | 16-lane SIMD + shared SiLU/GELU LUT + const-shift RNE | 64,741 (-21.1%) | 4-Lvl Bottom-Up (`mul8s`→`lane`→`red16`→top) | **PASS (`Verification SUCCEEDED`)** | **3,204 / 0** (16 + 80 + 24 + 3,084) |
| **11** | **`groq_csr_ctrl`** *(Comm)* | APB3 32-bit MMIO control plane, RW1C faults, IRQ, perf/ECC cnt | 7,657 | Flat DC `class.db` | **PASS (`Verification SUCCEEDED`)** | **713 / 0** (303P + 410FF) |
| **12** | **`groq_vxm_slice` (`P_PIPE_STAGE=1`)** *(Comm)* | 2-stage pipelined 16-lane VXM (`lane_s1`→reg→`lane_s2`) | 83,904 | 4-Lvl Bottom-Up (`mul8s`→`s1`→`s2`→top) | **PASS (`Verification SUCCEEDED`)** | **6,894 / 0** (16 + 63 + 56 + 6,759) |
| **13** | **`groq_head_reduce` (`P_PIPE_ARGMAX=1`)** *(Comm)* | 2-stage pipelined 26b reduction + ArgMax (`II=3` preserved) | 86,356 | Flat DC `class.db` | **PASS (`Verification SUCCEEDED`)** | **4,984 / 0** (1,054P + 3,930FF) |

**Formality Signoff Summary**: **13 / 13 modules `Verification SUCCEEDED`** — **38,761 / 38,761 compare points proven formally equivalent (`0 failing`, `0 unmatched`)**, including cross-tool RTL-to-SG13G2 silicon netlist proofs via `gen_sg13_func_lib.py`.

---

## 2. Physical Implementation (OpenROAD 2.0: IHP SG13G2 130nm & Nangate45 45nm)

The [OpenROAD script](../synth/dc_fm_openroad/openroad_pr.tcl) runs placement, CTS and global routing, then issues `estimate_parasitics -global_routing`. Wire delay and power in these reports are estimates. Detailed routing, extracted SPEF and foundry signoff remain outside this evidence.

### 2.1 Historical block optimizations

Three RTL changes improved the following block estimates.
1. **GF(2) Parallel XOR-Tree CRC-8 / CRC-16 + LFSR Scrambler (`groq_nim_realsync`, `groq_c2c_serdes_pcs`)**: Replaced 144-stage bit-serial CRC and 128-stage serial LFSR loops with depth-≤7 GF(2) XOR trees and applied GF(2) linearity to break the RX descrambler→CRC-16 serial path. **Unlocked 2.51×–2.84× Fmax on 130nm and 3.11×–4.25× Fmax on 45nm** (`PCS` reaches **140.9 MHz TT / 133.7 MHz SS** on 130nm and **593.3 MHz** on 45nm!).
2. **MXM Shared-Multiplier PE + Balanced 4-Level Adder Tree + Configurable INT8 Deployment (`groq_mxm_slice`)**: Shared one 8×8 signed multiplier across INT8/FP8, replaced 256× 32-bit dynamic FP8 shifters with exact 22-bit constant shifts, replaced 16-stage serial adder chains with 4-level balanced trees, and added `P_ENABLE_FP8/16`. **Slashed 16×16 MXM cell area by -60.9% (`4.60 → 1.80 mm²` core on 130nm; `0.512 → 0.200 mm²` core on 45nm)**, enabling **full CTS (5,445 sinks) + Global Route + global-route timing estimates at 67.6 MHz TT / 64.9 MHz SS (130nm) and 332.0 MHz (`+0.988 ns` slack, 45nm)**!
3. **VXM Shared LUT + Constant-Shift RNE Quantizer & HeadReduce 26-bit Narrowing (`groq_vxm_slice`, `groq_head_reduce`)**: Eliminated 33-bit dynamic barrel shifters, halved nonlinear LUT tables, and narrowed HeadReduce internal datapath from 32b to exact overflow-free 26b signed, reducing DC area by **-21.1% / -24.7%** and lifting SG13G2 TT Fmax to **59.1 MHz** (`VXM`) and **43.9 MHz** (`HeadReduce`).

### 2.2 IHP SG13G2 130nm global-route estimates by block

| Module | Flow Stage | Mapped Cells | Reported Area ($\text{mm}^2$) | Die Side / Util | TT Fmax (1.20V 25°C) | SS Fmax (1.08V 125°C) | Hold Slack (TT) | Total Power (TT) |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `groq_retire_port` (`LG_DEPTH=5`) | Post-Global-Route + CTS | 5,239 | **0.1296** | 520 um / 54% | **160.3 MHz** | **135.5 MHz** | +0.298 ns | 12.92 mW |
| `groq_sxm_slice` | Post-Global-Route + CTS | 8,790 | **0.2862** | 720 um / 60% | **182.8 MHz** | **180.1 MHz** | +0.305 ns | 30.75 mW |
| `groq_icu_slice` | Post-Global-Route + CTS | 4,313 | **0.1634** | 920 um / 21% | **103.6 MHz** | **101.7 MHz** | +0.291 ns | 8.40 mW |
| `groq_c2c_serdes_pcs` *(P0 GF(2))* | Post-Global-Route + CTS | 8,065 | **0.1339** | 540 um / 52% | **140.9 MHz** *(2.63×)* | **133.7 MHz** *(2.84×)* | +0.313 ns | 10.93 mW |
| `groq_nim_realsync` *(P0 GF(2))* | Post-Global-Route + CTS | 9,191 | **0.1525** | 560 um / 54% | **107.4 MHz** *(2.51×)* | **93.5 MHz** *(2.59×)* | +0.293 ns | 13.17 mW |
| `groq_mxm_slice` *(16×16 INT8, P0)* | **Post-Global-Route + CTS** | **151,316** *(-63.8%)* | **2.4437** *(1.800 core)* | 2,050 um / 60% | **67.6 MHz** *(+39%)* | **64.9 MHz** *(+71%)* | +0.276 ns | 85.05 mW |
| `groq_vxm_slice` *(P0 opt)* | Post-Global-Route + CTS | 40,463 | **0.5516** | 990 um / 60% | **59.1 MHz** *(+6.5%)* | **53.7 MHz** *(+6.4%)* | +0.303 ns | 18.31 mW |
| `groq_head_reduce` *(P0 26b)* | Post-Global-Route + CTS | 27,130 | **0.5147** | 970 um / 58% | **43.9 MHz** | **40.6 MHz** | +0.291 ns | 25.68 mW |
| `groq_weight_store` (18 SRAM macros) | Routed SG13G2 Macros | 18× `2048x64` | **8.8907** | 288 KiB SRAM | **174.5 MHz** | **105.0 MHz** | MET | — |

**Historical SG13G2 130nm block sums (Dual-16×16 INT8 MXM `W+E`, 288 KiB Resident SRAM)**:
- **Logic area sum**: `2 × 2.4437 + 0.5516 + 0.5147 + 0.2862 + 0.1634 + 0.1525 + 0.1339 + 0.1296` = **`6.82 mm²`** (down from **`11.14 mm²`**, **-38.8%** even after adding full CTS + routing area!).
- **Logic and SRAM area sum (130nm)**: **`15.71 mm²`** (`6.82 mm²` logic + `8.89 mm²` SRAM, down from `20.03 mm²`).
- **Standalone VXM estimates (130nm)**: **`53.7 MHz SS / 59.1 MHz TT`** (up from `36.1 MHz SS / 42.9 MHz TT`, **+48.7% SS / +37.8% TT**), with interconnect/MXM cleared to `64.9–133.7 MHz SS`.

### 2.3 Block estimates for SG13G2 and Nangate45

| Module | SG13G2 (130nm) Area | Nangate45 (45nm) Area | **Area Shrink** | SG13G2 TT Fmax | Nangate45 TT Fmax | **Fmax Gain** | Nangate45 Power (TT) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `groq_retire_port` | 0.1296 mm² | **0.0109 mm²** | **11.91×** | 160.3 MHz | **502.5 MHz** | **3.13×** | 6.06 mW |
| `groq_sxm_slice` | 0.2862 mm² | **0.0285 mm²** | **10.05×** | 182.8 MHz | **626.9 MHz** | **3.43×** | 15.22 mW |
| `groq_icu_slice` | 0.1634 mm² | **0.0099 mm²** | **16.52×** | 103.6 MHz | **656.8 MHz** | **6.34×** | 5.02 mW |
| `groq_c2c_serdes_pcs` *(P0)* | 0.1339 mm² | **0.0149 mm²** | **8.96×** | 140.9 MHz | **593.3 MHz** *(4.25× vs base)* | **4.21×** | 8.44 mW |
| `groq_nim_realsync` *(P0)* | 0.1525 mm² | **0.0163 mm²** | **9.37×** | 107.4 MHz | **433.7 MHz** *(3.11× vs base)* | **4.04×** | 9.96 mW |
| `groq_mxm_slice` *(16×16 INT8, P0)* | 2.4437 mm² | **0.2935 mm²** *(0.200 core)* | **8.33×** *(9.0× core)* | 67.6 MHz | **332.0 MHz** *(+0.988ns slack!)* | **4.91×** | 77.51 mW |
| `groq_vxm_slice` *(2-stage `P_PIPE_STAGE=1`)* | 0.6007 mm² | **0.0647 mm²** | **9.28×** | **87.8 MHz** *(58.0 SS)* | **343.8 MHz** *(+58.3% vs 1-stg!)* | **3.92×** | 31.24 mW |
| `groq_head_reduce` *(pipe `P_PIPE_ARGMAX=1`)* | 0.5706 mm² | **0.0559 mm²** | **10.21×** | **82.2 MHz** *(54.4 SS)* | **322.6 MHz** *(+52.8% vs comb!)* | **3.93×** | 32.61 mW |
| `groq_csr_ctrl` *(APB3 MMIO + RAS)* | 0.0443 mm² | **0.0047 mm²** | **9.40×** | **138.2 MHz** *(86.3 SS)* | **582.4 MHz** | **4.22×** | 3.58 mW |
| `groq_mem_slice` *(8 real SG13G2 SRAM macros)* | **2.7477 mm²** | — | — | **81.5 MHz** *(+0.007ns hold)* | — | — | 36.74 mW |
| **Commercial Single-Die `groq_lpu_chip_top`** *(CSR+DMA+Droop+8-Slice+Pipe2 VXM+IMEM+PCS)* | — | **1.3781 mm²** *(605,732 cells, 61% util)* | — | — | **`0/0/0` GRT overflow, 69,259-sink CTS, 33.37% usage, async rst MET @ 312.5 MHz** | — | **585.8 mW** |

The historical Nangate45 block-area sum was **0.793 mm²**. Its standalone MXM and pipelined HeadReduce estimates were 332.0 and 322.6 MHz TT. SG13G2 TT estimates for the MXM, pipelined VXM and pipelined HeadReduce were 67.6, 87.8 and 82.2 MHz, respectively. Integrated timing also depends on inter-block paths.

### 2.4 Predictive ASAP7 RVT estimates at TT and SS

> **Critical EDA Bug Caught & Fixed**: Cross-tool Synopsys Formality 7nm LEC discovered that `Yosys 0.53+81 dfflibmap` swaps `.RESETN` and `.SETN` on `DFFASRHQNx1_ASAP7_75t_R` (which would cause active-low reset-to-0 flip-flops to reset to `1` in the mapped design). We permanently fixed this with structural [`synth/dc_fm_openroad/asap7_dff_map_R.v`](../synth/dc_fm_openroad/asap7_dff_map_R.v) (`0` behavioral `assign ~`), proven 100% bit-exact in **Synopsys VCS against unmodified official ASAP7 UDP `asap7sc7p5t_SEQ_RVT_TT_220101.v` (`altos_dff_sr_0`)** and **13/13 Cross-Tool Synopsys Formality 7nm LEC blocks (`12,984 / 12,984` points, `0` fail)**.
> **Honest PDK Boundary**: ASAP7 is an open-source predictive 7nm FinFET RVT academic PDK (7.5-track RVT only, no LVT/SLVT cells, no foundry DRC/LVS signoff decks) — not a commercial TSMC/GF foundry NDA PDK.

| Module / Configuration (`ASAP7 7nm RVT`) | Cells / Macros | 45nm Area | **7nm Area (`mm²`)** | **45→7nm Shrink** | **7nm TT Fmax (0.70V 25°C)** | **7nm SS Fmax (0.63V 100°C)** | **7nm Power (TT)** | **7nm Leakage** | GRT Ovf |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `groq_axis_dma_bridge` (`P_ASYNC_CDC=1`) | 4,981 | 0.0121 mm² | **0.000907** (`907 µm²`) | **13.4×** | **1,298.5 MHz** *(+29.9ps MET)* | **941.2 MHz** | 2.43 mW | **0.55 µW** | `0/0/0` |
| `groq_sxm_slice` | 12,261 | 0.0285 mm² | **0.002032** (`2,032 µm²`) | **14.0×** | **1,256.7 MHz** *(+4.2ps MET)* | **956.6 MHz** | 7.86 mW | **1.21 µW** | `0/0/0` |
| `groq_c2c_serdes_pcs` | 5,755 | 0.0149 mm² | **0.001075** (`1,075 µm²`) | **13.9×** | **1,046.0 MHz** | **748.5 MHz** | 3.20 mW | **0.72 µW** | `0/0/0` |
| `groq_retire_port` | 5,329 | 0.0109 mm² | **0.000821** (`821 µm²`) | **13.3×** | **891.0 MHz** | **591.4 MHz** | 4.25 mW | **0.64 µW** | `0/0/0` |
| `groq_nim_realsync` | 6,312 | 0.0163 mm² | **0.001069** (`1,069 µm²`) | **15.2×** | **835.5 MHz** | **559.0 MHz** | 2.67 mW | **0.66 µW** | `0/0/0` |
| `groq_csr_ctrl` v2.0 | 3,975 | 0.0099 mm² | **0.000716** (`716 µm²`) | **13.8×** | **830.2 MHz** | **542.9 MHz** | 2.17 mW | **0.40 µW** | `0/0/0` |
| `groq_icu_slice` | 7,508 | 0.0099 mm² | **0.001369** (`1,369 µm²`) | **7.2×** *(pin)* | **658.3 MHz** | **428.9 MHz** | 4.23 mW | **0.87 µW** | `0/0/0` |
| `groq_c2c_kv_quant_rx_engine` (`P_PIPE=1`) | 7,058 | 0.0148 mm² | **0.001011** (`1,011 µm²`) | **14.7×** | **610.0 MHz** | **423.6 MHz** | 2.44 mW | **0.64 µW** | `0/0/0` |
| **`groq_mem_slice`** *(16× `fakeram7_2048x39`)* | `12,276` + **16 Macros** | *(130nm: 2.75 mm²)* | **0.056613** (`56,613 µm²`) | **48.5× vs 130nm** *(2× cap!)* | **581.6 MHz** *(128 KiB+ECC)* | 429.5 MHz ([SS logic, TT RAM](ASAP7_SRAM_MASKS.md#measured-tt-cost)) | 40.21 mW | **2.06 mW** | `0/0/0` |
| `groq_fwht16_bf16_rotator` | 11,157 | 0.0251 mm² | **0.001649** (`1,649 µm²`) | **15.2×** | **565.5 MHz** | **374.1 MHz** | 3.56 mW | **1.06 µW** | `0/0/0` |
| `groq_vxm_slice` (`P_PIPE_STAGE=1`) | 32,447 | 0.0647 mm² | **0.004799** (`4,799 µm²`) | **13.5×** | **531.8 MHz** | **367.8 MHz** | 10.32 mW | **3.07 µW** | `0/0/0` |
| **`groq_mxm_slice`** *(16×16 INT8)* | **123,726** | 0.2935 mm² | **0.018087** (`18,087 µm²`) | **16.2×** *(135× vs 130nm)* | **511.5 MHz** *(+5.6ps hold)* | **361.9 MHz** | **29.50 mW** | **12.30 µW** | `0/0/0` |
| `groq_head_reduce` (`P_PIPE_ARGMAX=1`) | 24,138 | 0.0559 mm² | **0.004052** (`4,052 µm²`) | **13.8×** | **479.5 MHz** | **325.5 MHz** | 12.16 mW | **2.84 µW** | `0/0/0` |
| **`groq_lpu_chip_top` v2.0** *(Unified LPX Die)* | **770,143** *(71,718+1,066 CTS)* | **1.8374 mm²** | **0.121919** (`480.6×480.6 µm`, 54%) | **15.1×** *(3.89× shorter WL)* | **`emerg_throttle_o +119.1 ps MET`** `@833 MHz`; `host_clk 1.18 GHz` | `host_clk 821 MHz` *(+70ps hold)* | **277.89 mW** | **90.83 µW** *(547× lower!)* | `0/0/0` |

**How to interpret these estimates**
- The historical block-area sums were 6.82 mm² (SG13G2), 0.793 mm² (Nangate45) and 0.0521 mm² (ASAP7). The configurations and libraries differ, so these sums cannot isolate the effect of process scaling.
- **511.5 MHz TT** applies to the standalone INT8 MXM. The pipelined HeadReduce block reached an estimated 479.5 MHz TT and 325.5 MHz SS. The older 770,143-cell top row reports a selected endpoint and the host clock. For core setup and hold on the 779,215-cell mapping, see [the PC and activation fanout run](CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout).
- **Illustrative arithmetic ceiling**. If both 16 × 16 INT8 arrays accept a full vector every cycle, counting a multiply and an add separately gives 2 × 16 × 16 × 2 = 1,024 operations/cycle. At a hypothetical 511.5 MHz this would be 523.776 GOPS. Actual throughput depends on the integrated clock, instruction schedule and data supply.
- The decode table below keeps simulated work per cycle separate from wall-clock projections. No hardware token rate follows from the isolated MXM or HeadReduce alone.

---

## 3. Historical Stories260K simulation cycles and projected decode rates

In P1.5 (`lowlat_pool`), combining **`WEST_EJECT=1`** (ejects results at Hop 1 instead of traversing 7 hops to MEM_E, cutting round-trip from 27 → 18 cycles), **`FAST_LAUNCH=1`** (eliminates 1-cycle FSM bubble per tile), **`KV_UNROLL=8`**, and **`LOOKAHEAD2=1`** (3-bank zero-conflict concurrent prefetch splitting even weights on Bank 0, activations on Bank 1, and odd weights on Bank 2 to overlap 18c compute || 16c `tail_load` || 17c `tile+2` fetch) broke the single-user latency wall by **-36.7% vs. `turbo_pool` (-43.3% vs. `tail_pool`)**:

| Workload (8-Chip Stories260K Cluster) | Cycles / Batch | Cycles / Token | Throughput (`tok/Mcycle`) | Gain vs. Baseline | Projected @ 130nm SS (`53.7 MHz`) | Projected @ 45nm TT (`211.1 MHz`) | Projected @ 45nm Pipe-VXM (`332.0 MHz`) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| Legacy `tail_pool` 1u | 5,930 | 5,930.0 | 168.63 | 1.00× | 9,054 tok/s | 35,605 tok/s | 55,983 tok/s |
| `turbo_pool` 1u (`9201`) | 5,313 | 5,313.1 | 188.21 | 1.12× | 10,105 tok/s | 39,739 tok/s | 62,482 tok/s |
| **`lowlat_pool` 1u (`9401`, P1.5)** | **3,363.5** | **3,363.5** | **297.31** | **1.76× vs tail / 1.58× vs turbo (-36.7% lat!)** | **15,963 tok/s** (62.6 µs/tok) | **62,774 tok/s** (**15.9 µs/tok**) | **98,701 tok/s** (**10.1 µs/tok**) |
| `turbo_pool` 4u sparse (`9202`) | 6,078 | 1,550.8 | 644.81 | — | 34,620 tok/s | 136,145 tok/s | 214,064 tok/s |
| **`lowlat_pool` 4u sparse (`9402`, P1.5)** | **4,678** | **1,205.5** | **829.50** | **+28.6% vs turbo** | **44,536 tok/s** | **175,140 tok/s** | **275,377 tok/s** |
| Legacy `tail_long` 16u dense (512 pos) | 21,759 | 1,359.9 | 735.32 | 1.00× | 39,479 tok/s | 155,255 tok/s | 244,111 tok/s |
| `turbo_pool` 16u dense (`9203`) | 11,487 | 718.0 | 1,392.81 | 1.89× vs tail | 74,780 tok/s | 294,078 tok/s | 462,385 tok/s |
| **`lowlat_pool` 16u dense (`9403`, P1.5)** | **10,141.8** | **633.9** | **1,577.60** | **2.15× vs tail / +13.3% vs turbo** | **84,701 tok/s** | **333,094 tok/s** | **523,732 tok/s** |
| **`lowlat_pool` 16u rolling swaps (`9404`, P1.5)** | **11,301** | **742.6** | **1,346.70** | **+15.0% vs turbo (`1,171.5`)** | **72,304 tok/s** | **284,342 tok/s** | **447,077 tok/s** |
| **`turbo_pool64` 64u dense (`9262`)** | **33,401** | **521.9** | **1,915.98** | **2.61× vs tail** | **102,869 tok/s** | **404,540 tok/s** | **636,067 tok/s** |

### Programmable VLIW Compiler & Universal Weight-Paged Runtime Highlights (P1 + P2)
- **True Software-Defined Full-Block VLIW (`prog_cluster 9105`)**: Complete 8-chip Transformer **SwiGLU FFN + Residual Add** compiled into pure 144-bit VLIW exercising **8/8 slices** with 2-slot zero-overhead hardware loops (`ICU_LOOP_SET`/`ICU_LOOP_DEC` piggybacked on `sync_mask[1:0]`): **64 HW loops, 14.88× IMEM compression (max depth 81 ≤ 1024)**, **5/5 VCS PASS** on real Stories260K Layer 0 weights (`0 errors`, 100% bit-exact).
- **Universal Model Runtime & Weight-Paged Overlay Compiler (`sw/groq_runtime.py`)**: Dynamically parses any standard `llama2.c` checkpoint without hardcoded dimensions, pages oversized models into SRAM/IMEM-legal overlays (`SRAM ≤ 1024 rows/bank`, `IMEM ≤ 1024 entries/slice`), and serves heterogeneous continuous batching (verified on real `stories260K.bin` → 4 overlays, 32-tenant serving; and scaled `stories15m` 15.19M params → 287 legal overlays, `imem=675 ≤ 1024`).

---

## 4. Architecture gaps by generation

The comparison uses the single-superlane `fullchip` configuration at `e5565ee`. A Groq 3 LPU (LP30) is one device. LPX is the 256-device rack. The source labels below refer to the references in §4.3. An unspecified detail means the cited material does not establish it.

### 4.1 Published designs and project implementation

| Dimension | First-generation TSP (T) | NVIDIA Groq 3 LPU (N, Q) | Project implementation at `e5565ee` |
| --- | --- | --- | --- |
| Scheduling and instruction supply | The compiler schedules 144 independent instruction queues with explicit Ifetch, NOP, Sync and Notify. | The compiler assigns operations and transfers to cycles. The cited sources leave the instruction encoding unspecified. | [Eight slices](../rtl/groq_pkg.sv) each have a project-defined 144-bit bundle. [ICU](../rtl/groq_icu_slice.sv) fetches by per-slice PC. The TSP's 144 counts queues and gives no basis for binary compatibility. |
| Vector execution | 20 superlanes of 16 elements. Instructions advance one tile per cycle and successive superlanes see a one-cycle offset. | Compute, memory and C2C use 320-byte vectors. The physical superlane count is unspecified here. | One 16-byte superlane in the physical run. The [chip top](../rtl/groq_lpu_chip_top.sv) broadcasts the IMEM output addressed by SL0 to every instantiated superlane in lockstep. |
| Streams and matrix units | 32 eastbound and 32 westbound streams per lane. Four 320 × 320 byte planes for INT8, paired for FP16. | NVIDIA describes MXM, VXM and SXM functions. These sources give no MXM array dimensions. | 16 streams per direction. [Two 16 × 16 MXMs](../rtl/groq_lpu_top.sv) in the single-superlane INT8 build. [The retimed path](MXM_CTRL_RETIME.md) accepts a vector every cycle with two cycles of latency. |
| On-chip storage | 220 MiB shared across 88 MEM slices. The compiler schedules bank accesses and instruction fetches. | NVIDIA specifies 500 MB per LPU (also reported as 480 MiB in Q) and 150 TB/s per LPU. The published rack totals are 128 GB and 40 PB/s. | Two [MEM slices](../sram_ip/groq_mem_slice.sv) with four banks each. The [reduced build](CHIP_ASAP7_DUAL_CORNER.md#configuration-and-provenance) uses synthesized storage. The 16-macro ASAP7 slice and 288 KiB SG13G2 store above are separate block experiments. |
| Interconnect | Send and Receive move 320-byte vectors between devices. | 96 links at 112 Gb/s each per LPU. The compiler schedules C2C transfers and the protocol compensates for clock drift. | [PCS](../rtl/groq_c2c_serdes_pcs.sv) and [eight-chip cluster](../rtl/groq_dragonfly_8chip_cluster.sv) RTL exercise protocol behavior. A physical link rate and 256-device timing remain unverified. |
| Timing evidence | Nominal 900 MHz on a 14 nm device. | Q reports 1.5 GHz per LPU. | [Predictive ASAP7 global routing](CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout) at 1,200 ps gives TT/SS core setup WNS of −2,306.9355/−3,702.1133 ps. Both corners fail setup. |

### 4.2 Derived limits and verification targets

- **Memory capacity.** For the reduced top, two sides × four banks × eight addresses × 16 bytes = **1 KiB of logical MEM payload** per superlane, excluding ECC, repair storage and IMEM. This follows from `P_MEM_ADDR_W=3`, `P_MEM_BANKS=4` and the 128-bit data word. IMEM has eight entries per slice. Software paging incurs transfer costs and leaves resident capacity unchanged.
- **Scaling to 20 superlanes.** Replicating the current datapath 20 times would match the first TSP's vector byte count. The DMA selector `dma_superlane_mask_i[sl % 8]` groups SL0, SL8 and SL16 under one bit. Independent addressing needs a wider or banked selector. A staggered implementation also needs cycle-accurate checks for instruction arrival, stream alignment, bank conflicts and barrier release across superlanes. The package constant `FULL_CHIP_SUPERLANES` alone provides none of these checks.
- **Telemetry.** At this baseline [the CSR block](../rtl/groq_csr_ctrl.sv) reads SL0's west + east zero-skip count and VXM maximum and sum at `0x060`. The active-cycle total at `0x07C` also covers SL0. The droop controller instead takes the minimum skip count across superlanes. The TSP paper describes CSR reporting of corrected errors, but the APB layout and zero-skip sampling cycle are project decisions. Verify any snapshot change against a cycle-indexed reference, including consecutive reads, reset, clear, the last active cycle and overflow.
- **Comparability.** A width ratio alone cannot predict utilization, throughput or timing. Compare identical numerical formats and workloads, document the actual clock and separate compiler stalls, paging and communication from useful matrix work. The Stories260K projections above do not establish product parity.

### 4.3 Primary sources and limits

- **T** — Abts et al., [Think Fast: A Tensor Streaming Processor (TSP) for Accelerating Deep Learning Workloads](https://groq.com/wp-content/uploads/2024/02/2020-Isca.pdf), ISCA 2020. See the abstract for process and clock, [p. 148](https://groq.com/wp-content/uploads/2024/02/2020-Isca.pdf#page=3) for queues and streams, [pp. 150–151](https://groq.com/wp-content/uploads/2024/02/2020-Isca.pdf#page=5) for ECC and staggered execution, and [pp. 152–153](https://groq.com/wp-content/uploads/2024/02/2020-Isca.pdf#page=7) for fetch, memory and MXM planes.
- **N** — NVIDIA, [Inside NVIDIA Groq 3 LPX](https://developer.nvidia.com/blog/inside-nvidia-groq-3-lpx-the-low-latency-inference-accelerator-for-the-nvidia-vera-rubin-platform/), Table 1 for rack figures and the discussion following Figure 3 for vector size, MEM, C2C and compiler scheduling.
- **Q** — NVIDIA, [Run Low-Latency Quantum Workloads on NVIDIA Groq 3 LPX](https://developer.nvidia.com/blog/run-low-latency-quantum-workloads-on-nvidia-groq-3-lpx/), “Introducing NVIDIA Groq 3 LPX,” Figure 2 and the following paragraphs for single-device clock and capacity. NVIDIA's two capacity labels are rounded specifications.
- **Design reference** — Groq, [Processor architecture, US20260368089A1](https://patents.google.com/patent/US20260368089A1/en), Figures 7 and 11 and “Instruction Dispatch and Instruction-Level Parallelism.” The application describes buffering, grouping, decoding, address generation and dispatch. It motivates modeling queue occupancy and fetch latency, without establishing the physical cycle count or binary format of a shipping device.
