# Groq LPU / TSP & NVIDIA Groq 3 LPX
**An independent tensor-streaming processor implementation in SystemVerilog.** Follow an operand from a compiler-assigned cycle through a matrix multiply to a vector consumer, then inspect the verification and physical timing evidence for that path.

[简体中文](README.zh-CN.md)　·　[Architecture guide](docs/ARCHITECTURE.md)　·　[Five figures (PDF)](docs/figures/architecture.pdf)　·　[Quick start](#quick-start)　·　[Results](#verification-and-timing)　·　[MIT](LICENSE)

> [Engineering branch](https://github.com/docluka77/groq-lpu-lpx/tree/rgsver/uvm-regression) · Architecture checked at [`e814578`](https://github.com/docluka77/groq-lpu-lpx/commit/e8145786375322e40d6320ca93dbc0385de10b1a). Figure 3 records the earlier `e5565ee` global route.
> The default `main` checkout keeps the [earlier source snapshot and guide](https://github.com/docluka77/groq-lpu-lpx/blob/f3cd4d52701f6dcc04840ee2d8d9a406255a0d89/README.md). Use the clone command below for the illustrated implementation.

[Text layout and evidence](docs/ARCHITECTURE.md#evidence-map) · [Repository images](docs/figures/README.md) · [PDF mirror](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/architecture.pdf)

[![Single-chip interfaces and the eight slices of one superlane, with sixteen registered streams in each direction](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/soc.png)](docs/ARCHITECTURE.md#one-chip)

*Figure 1. The optional AXI clock crossing is enabled here. Each superlane carries 16 streams in each direction. A read taps a 128-bit stream as it advances one position per clock.*

**Slice order**　`0 NIM ⇄ 1 MEM_W ⇄ 2 SXM ⇄ 3 VXM ⇄ 4 MXM_W ⇄ 5 ICU ⇄ 6 MXM_E ⇄ 7 MEM_E`

The project explores the functional slicing and static scheduling described in Groq’s [ISCA 2020 paper](https://groq.humain.ai/wp-content/uploads/2024/02/2020-Isca.pdf) and [ISCA 2022 paper](https://groq.humain.ai/wp-content/uploads/2023/05/GroqISCAPaper2022_ASoftwareDefinedTensorStreamingMultiprocessorForLargeScaleMachineLearning-1.pdf). [NVIDIA describes LPX](https://developer.nvidia.com/blog/inside-nvidia-groq-3-lpx-the-low-latency-inference-accelerator-for-the-nvidia-vera-rubin-platform/) at rack scale. **The 144-bit encoding, eight-position layout and RTL here are project designs.** No vendor binary compatibility or production silicon results are claimed.

## Follow one operand

With weights already loaded, a west SRAM read issued at cycle 0 reaches the west MXM at cycle 4. The multiply takes two cycles to inject a result. One westbound hop puts it at the vector unit in cycle 7. The compiler must reserve that stream at the right time.

[![A 144-bit slice word and a worked read at cycle 0, MAC at 4 and vector use at 7](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/schedule.png)](docs/ARCHITECTURE.md#scheduling)

*Figure 2. Worked schedule using the project latency table. Each slice has its own 144-bit word and PC. The diagram illustrates the timing rule, independent of any benchmark trace.*

| Trace the design | Start here | What to inspect |
|---|---|---|
| Program → instructions | [Model compiler](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/compiler/groq_model_compiler.py) · [Assembler](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/compiler/groq_assembler.py) · [GBIN](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/sw/groq_gbin.py) | Overlay allocation, instruction packing and checksums |
| Instructions → streams | [ISA](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_pkg.sv) · [ICU](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_icu_slice.sv) · [Fabric](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_stream_fabric.sv) | Issue gating, stream direction, consumption and collision checks |
| Streams → arithmetic | [INT8 datapath](docs/ARCHITECTURE.md#matrix-slice) · [MXM RTL](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_mxm_slice.sv) | Signed products, reduction and 32-bit wraparound |
| Chip → host | [Chip top](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_lpu_chip_top.sv) · [CSR](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_csr_ctrl.sv) · [DMA](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_pcie_c2c_dma.sv) | APB control, reset, bank arbitration and telemetry |
| Cluster → readback | [Cluster diagram](docs/ARCHITECTURE.md#eight-chip-regression) · [Testbench](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/uvm_tb/vcs/prog_cluster/tb.sv) | Eight programmable cores, PCS links and the switch |

## Quick start

Use a fresh Linux checkout with Python 3 and NumPy. The **golden-model tests** run without a PDK or commercial simulator. Some tests regenerate files under `arch_model/vectors/`.

```bash
git clone --branch rgsver/uvm-regression https://github.com/docluka77/groq-lpu-lpx.git
cd groq-lpu-lpx
python3 -B -m unittest discover -s arch_model -p 'test_*.py' -v
```

<details>
<summary>Lint the complete chip with Verilator, with and without AXI clock crossing</summary>

Run from the checkout root in Bash. The file list comes from the same manifest as the chip testbench.

```bash
set -euo pipefail
mapfile -t rtl < <(grep -E '^(rtl|sram_ip)/.*\.sv$' uvm_tb/vcs/chip_commercial/sources.f)
for cdc in 0 1; do
  verilator --lint-only -Wall -Irtl -Isram_ip "-GP_ENABLE_AXIS_CDC=1'b$cdc" \
    --top-module groq_lpu_chip_top "${rtl[@]}"
done
```
</details>

<details>
<summary>Replay VCS/UVM, the service self-test and both cluster configurations</summary>

Use a configured VCS/UVM 1.2 environment with Verilator, NumPy, SentencePiece, PyTorch and the Stories260K assets. Set `GROQ_RUNS` to your output directory and `STORIES_MODEL` to the directory containing `stories260K.bin` and `tok512.model`. See [environment setup](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/WSL_RECOVERY.md) and [the replay guide](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/MXM_CTRL_RETIME.md#replay).

```bash
set -euo pipefail
: "${GROQ_RUNS:?set output root}" "${STORIES_MODEL:?set Stories260K directory}"
export GROQ_RUNS STORIES_MODEL
mkdir -p "$GROQ_RUNS"
run=$(mktemp -d "$GROQ_RUNS/readme.XXXXXXXX")
bash synth/dc_fm_openroad/run_step0.sh "$run/chip"
python3 -B uvm_tb/vcs/run.py --out "$run/default" --jobs 1 prog_cluster
python3 -B uvm_tb/vcs/run.py --out "$run/int8" --jobs 1 --mxm-int8-only prog_cluster
python3 -B synth/dc_fm_openroad/check_mxm_programs.py "$run/default/prog_cluster" "$run/int8/prog_cluster"
```
</details>

## Verification and timing

Recorded evidence through [`e5565ee`](https://github.com/docluka77/groq-lpu-lpx/commit/e5565ee5e1851ae487cbaf5dc396ef1a470c6253). The top-level route, the eight-chip testbench and the equivalence runs cover different hardware scopes.

| Scope | Recorded result | Evidence |
|---|---|---|
| Single-chip integration | 6/6 VCS/UVM cases, including concurrent RUN and MBIST on 1, 2 and 4 superlanes | [Functional checks](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/MXM_CTRL_RETIME.md) |
| Programmable cluster | 6/6 cases in each build. Seed 9106 used cropped Stories260K weights and synthetic KV history. **569 cycles**, three readbacks. This case does not establish model accuracy | [Programs and workload](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/MXM_CTRL_RETIME.md) |
| Retimed INT8 MXM | 12,288 sampled edges comparing the old RTL, new RTL and a scalar model | [Test harness](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/synth/dc_fm_openroad/run_mxm_retime.sh) |
| Block equivalence | Five DC comparisons, 14,228 points. Five ASAP7 comparisons, 13,956 points, including SAT-checked normalized references | [LEC scope and limits](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/MXM_CTRL_RETIME.md#cross-tool-equivalence-on-predictive-asap7) |

[Later pre-placement STA](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/MEM_ADDRESS_PRESELECT.md) on the reduced `a5fd3c1` chip used ideal clocks and FF storage. Core setup was −955.0883 ps TT and −2048.9241 ps SS, from `csr_dot_mode[2]` to the low-precision DOT tree. The older global route below includes estimated wire delay. The two stages cannot measure a speedup.

### Historical global route · e5565ee

One superlane, four banks per memory slice, three address bits and eight IMEM entries per slice. Both INT8 MXMs, the pipelined VXM and sampler, LPX engines and AXI clock crossing are enabled. The **1,200 ps core target still fails setup**. Hold, maximum slew and maximum capacitance pass in both reported corners.

| ASAP7 corner | Core setup | Core hold | Host setup | Host hold |
|---|---:|---:|---:|---:|
| TT · 0.70 V · 25 °C | −2,306.94 ps | +24.61 ps | +1,465.54 ps | +43.95 ps |
| SS · 0.63 V · 100 °C | −3,702.11 ps | +32.08 ps | +1,076.30 ps | +63.61 ps |

[![Core critical path and paired TT and SS setup slack, with the worst SS value of minus 3.702 nanoseconds](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/timing.png)](docs/ARCHITECTURE.md#timing)

*Figure 3. The earlier path crossed PC range checking and east MXM operand selection before counting zeros for the APB read. Later INT8 RTL computes per-stream counts before selecting one.*

[OpenROAD run](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout) · [Measured JSON](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/synth/dc_fm_openroad/ppa_measured.json) · [Readiness audit](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/COMMERCIAL_READINESS_AUDIT.md)

These values use estimated parasitics after M2–M9 global routing on the **predictive ASAP7 PDK**. Zero global overflow does not establish detailed-route DRC, extracted timing or foundry signoff. Full-chip RTL-to-gate equivalence remains open.

## Explore further

- **Hardware** · [SRAM and ECC](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/sram_ip/README.md) · [Sampler pipeline](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/SAMPLER_PIPELINE.md) · [Network and replay](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/pcs_and_switch_review.md)
- **Workloads** · [Operator tests](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/LLM_OPERATOR_BENCHMARKS.md) · [Long-context and Qwen experiments](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/COMMERCIAL_32K_7B_CHIP_EVAL.md). These earlier reports mix RTL cases and GPU evaluation. The 569-cycle case does not measure full-model token throughput.
- **Engineering records** · [Documentation index](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/README.md) · [Architectural gaps](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/GROQ_ARCH_GAP_AUDIT.md) · [Prior module catalog and regression matrices](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/README.md)

This is an independent project with no affiliation to Groq or NVIDIA. The [MIT license](LICENSE) applies to project code. External models, PDKs, tools and cited publications retain their own terms.
