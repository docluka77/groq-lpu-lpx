# Groq LPU / TSP & NVIDIA Groq 3 LPX

[简体中文](README.zh-CN.md) · [12-figure atlas](docs/atlas/README.md) · [PDF](docs/atlas/streaming-atlas.pdf) · [Editable diagrams](docs/atlas/architecture.drawio) · [Quick start](#quick-start) · [Engineering branch](https://github.com/docluka77/groq-lpu-lpx/tree/rgsver/uvm-regression)

**Can a compiler schedule a value all the way from SRAM to a vector instruction?** This independent SystemVerilog implementation lets you trace the instruction, check the integer result and inspect the physical paths that limit the clock.

[![OpenROAD guide density and two-corner slack for the reduced single-superlane chip](docs/atlas/01-routing.png)](docs/atlas/README.md#route)

*Figure 1. OpenROAD global routing guides for a reduced single-superlane chip on predictive ASAP7. Warm colors mark more overlapping guide rectangles. The 1,200 ps core target still fails setup in both corners.*

| Question | Evidence | Scope |
|---|---|---|
| What runs on the model cluster? | [Five Stories260K decoder blocks](#one-attention-head) · 374,592 integer observations | Three native runs on an eight-LPU cluster |
| What did simulation check? | [48 suites](docs/atlas/suites.csv) · 137 positive cases and 23 detected faults | Archived VCS runs covering multiple testbenches |
| What limits the clock? | [Nine global routes](#verification-and-timing) · one slew violation on the retained route | A separate chip top with reduced storage |

> **Checkout guide.** `main` hosts this publication and an [earlier source tree](https://github.com/docluka77/groq-lpu-lpx/tree/f3cd4d52701f6dcc04840ee2d8d9a406255a0d89). The examples below use [`dcb5a37`](https://github.com/docluka77/groq-lpu-lpx/tree/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916). Hardware links point to that revision. The native cluster and the physical chip use different tops.

## Follow one operand

Each superlane contains eight functional slices. In each direction, sixteen 128-bit streams advance one position per cycle. A slice can tap a passing value. With weights resident and the required stream slots available, a west SRAM read at cycle 0 reaches the west matrix unit at cycle 4. Two compute cycles and one westbound hop put the result at the vector input at cycle 7.

[![A west read at cycle 0 reaches the matrix unit at 4 and the vector unit at 7](docs/atlas/02-superlane.svg)](docs/atlas/README.md#stream)

*Figure 2. This is a calculation from the [compiler latency table](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_deterministic_compiler.py). The example ends at the VXM input because the latency of the next result depends on the selected VXM pipeline.*

[System diagram](docs/ARCHITECTURE.md#one-chip) · [Fabric](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_stream_fabric.sv) · [Instruction control](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_icu_slice.sv) · [INT8 matrix pipeline](docs/ARCHITECTURE.md#matrix-slice) · [Chip interfaces](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_lpu_chip_top.sv)

## Quick start

Use a fresh Linux directory with Python 3 and NumPy. The examples use the project compiler and need no PDK, model weights or commercial EDA installation.

```bash
git clone --branch rgsver/uvm-regression https://github.com/docluka77/groq-lpu-lpx.git
cd groq-lpu-lpx
git switch --detach dcb5a3799f81e9ad3220cc0bab0c62c3d5933916
python3 -B - <<'PY'
from compiler.groq_deterministic_compiler import GroqVliwInstr, StreamReservationTable

arrival = StreamReservationTable.compute_arrival_cycle
mxm = arrival(0, 1, 4)
vxm = arrival(mxm, 4, 3)
word = "300070081808000000000000000000000000"
op = GroqVliwInstr.unpack144(int(word, 16))
assert op.to_hex36() == word
assert (mxm, vxm) == (4, 7)
print(mxm, vxm)
print(op.target_slice, op.vxm_op, op.prec_mode, op.src_stream_a, op.dst_stream)
PY
```

The first line, `4 7`, gives the two arrival cycles. The second, `3 7 8 3 4`, decodes the vector instruction below as slot 3, EXP opcode 7, Q12 precision 8, source stream 3 and destination stream 4.

<details>
<summary>Run the 22 golden-model tests and optional dual-CDC lint</summary>

Run in the checkout above. The tests can regenerate files under `arch_model/vectors/`.

```bash
python3 -B -m unittest discover -s arch_model -p 'test_*.py' -v
```

With Verilator on PATH, run this separate check in Bash. Both configurations were checked with Verilator 5.054.

```bash
set -euo pipefail
mapfile -t rtl < <(grep -E '^(rtl|sram_ip)/.*\.sv$' uvm_tb/vcs/chip_commercial/sources.f)
for cdc in 0 1; do
  verilator --lint-only -Wall -Irtl -Isram_ip "-GP_ENABLE_AXIS_CDC=1'b$cdc" \
    --top-module groq_lpu_chip_top "${rtl[@]}"
done
```

[Licensed tool setup](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/WSL_RECOVERY.md) · [Full VCS replay](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/REGRESSION_4AB2E8C.md#rebuild-from-frozen-inputs) · [Integrated RTL inputs](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md#complete-regression-and-numerical-checks) · [Formality and routing](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md#replay-the-checks)

</details>

## One attention head

What does an attention instruction do in hardware? The [native compiler](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_native_layer.py) issues eight 144-bit slots per row. At PC 812, a read, a stream pass, a vector exponential and a write descriptor cooperate on one causal row. The vector instruction lives at sparse address `0x01963`.

[![Slots, bit widths and nonzero fields of the Q12 EXP instruction at PC 812](docs/atlas/03-instruction.svg)](docs/atlas/README.md#word)

*Figure 3. The exact word comes from the 20,343-row [Stories260K program](docs/atlas/README.md#word). Inspect the [46 sparse writes](docs/atlas/issue.csv) around this instruction.*

In layer 0, head 0, the query at zero-based position 3 can see four keys. VCS recorded the integer factors **10,369 + 2,387 + 7,127 + 65,536 = 85,419**. The other twelve positions are masked. Every one of the 1,920 attention records across the three runs satisfied the denominator and causal-mask checks.

[![Measured causal attention weights for layer zero and the four factors at query 3](docs/atlas/06-attention.svg)](docs/atlas/README.md#weights)

*Figure 4. Color encodes each factor divided by its row sum. The chart uses [the recorded factors](docs/atlas/factors.csv) from seed 9710. All values can be read without the image.*

<details>
<summary>See the issue timing, the eight-LPU datapath and the three run counts</summary>

[![Two NOP delays separate QK, EXP and VMUL in the issued program](docs/atlas/05-cycles.svg)](docs/atlas/README.md#issue)

PC 811 delays the EXP issue by occupying two clocks. PC 813 occupies three. The [timing derivation](docs/atlas/README.md#issue) assumes no extra stalls.

[![Outer instructions, eight LPU matrix kernels and the causal attention path](docs/atlas/04-native.svg)](docs/atlas/README.md#native)

| Seed | Input | Issued rows | MXM tiles | Busy cycles |
|---|---|---:|---:|---:|
| 9710 | A, 16 positions | 20,343 | 115 | 83,946 |
| 9711 | A, 15 then 1 | 20,606 | 230 | 145,856 |
| 9712 | B, 16 positions | 20,343 | 115 | 83,946 |

The prefix-plus-append run reproduces the 1,856 records of the full pass. Its cycle count covers both calls. The test ends at decoder residuals. It does not measure autoregressive token throughput.

[Native execution](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/NATIVE_Q12.md) · [Trace hashes](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/native_layer_measured.json) · [Independent reference](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/STORIES_FULL_VLIW.md) · [Testbench](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/uvm_tb/vcs/native_layer/tb.sv)

</details>

## Arithmetic and data movement

The [DOT engine](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_mxfp8_nvfp4_dot_engine.sv) reduces sixteen signed terms with fourteen carry-save compressors. Moving a known block mask to the end of the tree preserves a **two-cycle latency and one new operation per cycle**. The packed NVFP4 path applies the mask before its optional E4M3 scale multiplication.

[![Six carry-save layers reduce 16 terms before block masking](docs/atlas/07-dot.svg)](docs/atlas/README.md#dot)

*Figure 5. The 29-bit tree preserves the complete signed sum. The separate zero counters still record skipped lanes.*

<details>
<summary>How DMA rejects a corrupt broadcast and how each datapath was verified</summary>

[![The parity veto and both bank checks jointly gate a DMA broadcast](docs/atlas/08-dma.svg)](docs/atlas/README.md#dma)

The [asynchronous bridge](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_axis_dma_bridge.sv) stores sixteen parity bits with each FIFO beat. [DMA](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_pcie_c2c_dma.sv) checks all bytes while resolving the two bank requests. A valid parity error suppresses both broadcast writes. The eight-row FIFO costs 128 extra storage bits.

[![Separate equivalence scopes for DOT, DMA, bridge and native LPU](docs/atlas/09-evidence.svg)](docs/atlas/README.md#proof)

DC/Formality proved all 269 DOT points with an example library. On ASAP7 an independent ABC check covered 164 successor bits and 105 outputs. The corresponding Formality attempt left 34 points unverified. The [native cluster LPU](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/NATIVE_BANKS.md#incremental-result) has a separate proof boundary.

</details>

## Verification and timing

The [case snapshot](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/uvm_tb/vcs/snapshot_dot_dma.json) records 160 VCS cases with the intended verdicts. Two additional checks remain open. The zero-warning gate rejected the tool diagnostics. Native and legacy calculations agreed with each other, but 345 of 420 historical floating statistics differed, with a maximum absolute deviation of 3.8147 × 10⁻⁶. [Regression details](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/regression_dot_dma.json)

[![Nine full-chip global-route trials with setup, hold and slew results](docs/atlas/11-slack.svg)](docs/atlas/README.md#trials)

*Figure 6. The two-net repair (`polishA`) has the fewest slew violations among routes that meet hold. Four-bit shortening slightly improves setup but raises the slew count from 1 to 11.*

| Retained route | Setup WNS | Hold WNS | Nonpositive max endpoints |
|---|---:|---:|---:|
| TT · 0.70 V · 25 °C | −1,137.3966 ps | +24.6836 ps | 43,945 |
| SS · 0.63 V · 100 °C | −2,224.2964 ps | +31.2221 ps | 60,868 |

The worst SS path starts at DOT weight bit 86. After the last input delay buffer, **3,265.55 ps** remain to the capture register. Meanwhile the DMA overlap register launches the worst reported path at **26,723** SS endpoints. These two observations motivate different timing fixes.

<details>
<summary>Inspect the metal layers and the measured path intervals</summary>

[![Four views of M2 through M9 global routing guides on the same scale](docs/atlas/10-metals.png)](docs/atlas/README.md#layers)

[![Split path delays and maximum-delay endpoints by launch register](docs/atlas/12-paths.svg)](docs/atlas/README.md#paths)

[Layer totals](docs/atlas/guides.csv) · [Pin-to-pin intervals](docs/atlas/intervals.csv) · [Nine routes](docs/atlas/routes.csv) · [Analysis code](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/synth/dc_fm_openroad/chip_routed_launches.py)

</details>

The retained route uses propagated clocks and global-route parasitic estimates. Its TT vectorless power estimate is 299.530 mW. Detailed routing, extracted timing, production DRC and full-chip RTL-to-gate equivalence remain open. [Scope and replay](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md) · [Measured JSON](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/synth/dc_fm_openroad/ppa_measured.json)

## Explore further

- **Software** · [Assembler](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_assembler.py) · [Model compiler](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_model_compiler.py) · [GBIN](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/sw/groq_gbin.py) · [Driver](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/sw/groq_driver.py) · [Server](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/sw/groq_server.py)
- **Hardware** · [Memory and ECC](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/sram_ip/README.md) · [Cluster storage](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/NATIVE_BANKS.md) · [Sampler](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/SAMPLER_PIPELINE.md) · [Links and replay](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/pcs_and_switch_review.md)
- **Workloads** · [Operator tests](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/LLM_OPERATOR_BENCHMARKS.md) · [Qwen and 32K context](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/COMMERCIAL_32K_7B_CHIP_EVAL.md). The latter includes separate RTL workloads and GPU model evaluation.
- **Archive** · [Original five plates](docs/figures/architecture.pdf) · [Historical global route · e5565ee](docs/ARCHITECTURE.md#timing) · [Document index](docs/README.md) · [Open engineering work](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/COMMERCIAL_READINESS_AUDIT.md)

### Research context

The public references are [Abts et al., ISCA 2020](https://doi.org/10.1109/ISCA45697.2020.00023) on functional slicing, [Abts et al., ISCA 2022](https://doi.org/10.1145/3470496.3527405) on scheduled interconnect, and [NVIDIA’s Groq 3 LPX overview](https://developer.nvidia.com/blog/inside-nvidia-groq-3-lpx-the-low-latency-inference-accelerator-for-the-nvidia-vera-rubin-platform/) for rack-level context. The eight-position layout, 144-bit format, Q12 extensions and RTL are project designs. Vendor binary compatibility is unverified.

Independent project, unaffiliated with Groq or NVIDIA. [MIT license](LICENSE) for repository code. Third-party materials retain their own terms.
