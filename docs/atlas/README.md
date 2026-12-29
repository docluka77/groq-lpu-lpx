# Tensor streaming from one instruction to global routing

[Project home](../../README.md) · [中文图解](README.zh-CN.md) · [PDF atlas](streaming-atlas.pdf) · [Editable diagrams](architecture.drawio) · [Earlier architecture guide](../ARCHITECTURE.md)

Figures 1, 2 and 7–12 cover the chip, its components and proof boundaries. Figures 3–6 follow the separate native Stories260K cluster. Figure 9 separates the two proof scopes. Source links pin [`dcb5a37`](https://github.com/docluka77/groq-lpu-lpx/tree/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916). The nine routes were recorded by [`4d09eae`](https://github.com/docluka77/groq-lpu-lpx/commit/4d09eae2278012e95b084b325382de2a7ce2988d).

[1 · What was routed?](#route)　[2 · When does an operand arrive?](#stream)　[3 · Decode PC 812](#word)　[4 · The native execution boundary](#native)　[5 · Derive the two waits](#issue)　[6 · Recompute the denominator](#weights)　[7 · A late block mask](#dot)　[8 · Broadcast atomicity](#dma)　[9 · Which claims survive verification?](#proof)　[10 · Read the layer maps](#layers)　[11 · Why keep the two-net repair?](#trials)　[12 · Where is the delay?](#paths)

<a name="route"></a>

## 01　What was routed?

![OpenROAD guide density and two-corner slack for the reduced single-superlane chip](01-routing.png)

The cover comes from `polishA/route.guide`. Its 993,891 net records cover the 518.4 µm square die. For each rectangle [x₀,x₁) × [y₀,y₁), count one hit in each covered grid cell on its layer. Sum layers M2–M9, average 2 × 2 cells for display and clip the palette at 60. The lower left is the die origin. A bright patch means many overlapping guides. Capacity, detailed wire locations and DRC require other checks.

The [measurement record](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/synth/dc_fm_openroad/ppa_measured.json) binds the 782,012-cell raw map to this reduced chip flow. The 134,104 µm² cell area and 9,023,010 µm wire length belong to the routed checkpoint. The 299.530 mW TT estimate uses no activity vectors. The raw guide remains in the experiment archive. Its SHA-256 is `191882a2d6a0f30732b8d9fba10c763c4fca0913ffbe8acc701b28ffa7d8f99b`.

[SVG](01-routing.svg) · [PNG](01-routing.png)

<a name="stream"></a>

## 02　When does an operand arrive?

![A west read at cycle 0 reaches the matrix unit at 4 and the vector unit at 7](02-superlane.svg)

For an unobstructed path the compiler adds producer latency and slice distance to issue time. MEM W at position 1 issues at 0 and injects at 1. The token crosses SXM and VXM to reach MXM W at 4. The westbound result leaves at 6 and reaches VXM at 7. This calculation assumes preloaded weights and free channels. A local overwrite can change what a downstream slice receives.

Check the [latency table and reservation code](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_deterministic_compiler.py), [fabric RTL](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_stream_fabric.sv) and [previous eight-chip test](../ARCHITECTURE.md#eight-chip-regression). The model example and the native Q12 program below use different scheduling contracts.

[SVG](02-superlane.svg) · [FigureSpec](specs/Superlane.json) · [draw.io](architecture.drawio)

<a name="word"></a>

## 03　Decode PC 812

![Slots, bit widths and nonzero fields of the Q12 EXP instruction at PC 812](03-instruction.svg)

The sparse image writes slot 0 first to clear unused slots. The encoder then emits nonzero words. PC 812 has five writes and four functional operations. The word address is 8 × PC + slot. The fields of `0xa060` encode file 10 (scores), layer 0, token 3 and vector 0. File 11 at `0xb060` holds the mass. Both MEM slots carry vector length 4.

[Compiler](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_native_layer.py) · [Bit packing](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/compiler/groq_deterministic_compiler.py) · [Exact writes, PC 807–814](issue.csv)

| Slot | Address | 144-bit payload in hex |
|---:|---|---|
| 0 | `0x01960` | `000000000000000000000000000000000000` |
| 1 | `0x01961` | `101000000004000000a06000040000000000` |
| 2 | `0x01962` | `200100001006000000000000000000000000` |
| 3 | `0x01963` | `300070081808000000000000000000000000` |
| 7 | `0x01967` | `703000002000000000b06000040000000000` |

[SVG](03-instruction.svg)

<a name="native"></a>

## 04　The native execution boundary

![Outer instructions, eight LPU matrix kernels and the causal attention path](04-native.svg)

The [cluster](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_native_cluster.sv) uses the ICU and an extended 16-lane, 32-bit Q12 vector path. Matrix work runs on eight LPUs. Five decoder blocks produce a residual vector for each position. The [testbench](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/uvm_tb/vcs/native_layer/tb.sv) records 960 stage vectors, 640 attention rows and 256 readout words per positive run. Each trace contains 1,856 lines with 124,864 observed integers.

The [full, prefix and append images](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/native_layer_measured.json) contain 20,343, 18,788 and 1,818 rows. Reassembling all three reproduced the archived bytes. The respective sparse write counts are 104,110, 96,183 and 9,205. The 15 + 1 test reuses KV between calls. It doubles tile launches from 115 to 230 and reproduces the full pass trace. The independent [Qwen and long-context experiments](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/COMMERCIAL_32K_7B_CHIP_EVAL.md) have different hardware and host participation.

[SVG](04-native.svg) · [FigureSpec](specs/Native.json) · [draw.io](architecture.drawio)

<a name="issue"></a>

## 05　Derive the two waits

![Two NOP delays separate QK, EXP and VMUL in the issued program](05-cycles.svg)

PC 807 issues the first Q·K at relative cycle 0. The fourth issues at +3 and commits at +6. `NOP_DELAY(1)` occupies +4 and +5. EXP issues at +6 and reads the scores at +7. `NOP_DELAY(2)` occupies +7 through +9. The denominator commits at +9. The first VMUL issues at +10.

These times follow the compiled program and [pipeline contract](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/NATIVE_Q12.md#numeric-and-storage-details). A trace record verifies a value at observation time. It does not supply this relative cycle axis. Actual busy cycles include stalls.

[SVG](05-cycles.svg)

<a name="weights"></a>

## 06　Recompute the denominator

![Measured causal attention weights for layer zero and the four factors at query 3](06-attention.svg)

In record type 13 the first four fields are layer, record type, query and head. The denominator precedes 16 signed scores and 16 factors. For query 3 the scores are 24,310,936, −44,391,149, 6,756,836 and 112,230,925. The fourth factor is 65,536, or 76.72% of the mass. The color scale uses a square-root transform for visibility. The bar lengths use linear shares.

The following check reads the [16 rows](factors.csv) included here. Run it from the repository root on `main`. The archive audit separately checked every head in all five layers on seeds 9710–9712. [Trace hashes and mutation checks](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/native_layer_measured.json)

```python
import csv
with open("docs/atlas/factors.csv", newline="") as f:
    rows = list(csv.DictReader(f))
assert len(rows) == 16
for i, row in enumerate(rows):
    factors = [int(row[f"key_{j}"]) for j in range(16)]
    assert int(row["query"]) == i
    assert not any(factors[i+1:])
    assert sum(factors) == int(row["denominator"]) > 0
print(rows[3]["denominator"])  # 85419
```

[SVG](06-attention.svg)

<a name="dot"></a>

## 07　A late block mask

![Six carry-save layers reduce 16 terms before block masking](07-dot.svg)

Each signed term fits in 25 bits. The sum of sixteen ranges from −2²⁸ to 2²⁸ − 16. In a 29-bit tree, fourteen 3:2 compressors reduce sixteen inputs to two without discarding a significant result bit. One carry-propagating adder finishes the sum. A known block decision masks that result. Unknown control values retain the original four-state behavior. The packed path separately masks the 32-sublane result before an optional scale multiply.

Under the same **pre-placement** assumptions the SS scale-to-sum slack changed from −1,979.9602 to −1,526.3184 ps. The SS violating endpoint count still increased by 110. [DOT RTL](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_mxfp8_nvfp4_dot_engine.sv) · [Matched comparison](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md#full-chip-setup-before-placement)

[SVG](07-dot.svg) · [FigureSpec](specs/DOT.json) · [draw.io](architecture.drawio)

<a name="dma"></a>

## 08　Broadcast atomicity

![The parity veto and both bank checks jointly gate a DMA broadcast](08-dma.svg)

The asynchronous FIFO grows from 131 to 147 bits per row. Stored parity covers 16 bytes of payload. A forced flip of data bit 37 gives syndrome `0x0010` for byte 4. The valid-qualified veto preserves grant behavior on unknown inputs. Broadcast requires both banks, so one busy bank suppresses both grants. Parity has limited coverage of even-weight corruptions.

SS pre-placement slack through the west grant improves by 213.4100 ps and through the east grant by 131.4773 ps. After placement and global routing both still fail. [Bridge](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_axis_dma_bridge.sv) · [DMA](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/rtl/groq_pcie_c2c_dma.sv) · [Induction harness](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/formal/axis_dma_bridge/axis_bridge_equiv.sv)

[SVG](08-dma.svg) · [FigureSpec](specs/DMA.json) · [draw.io](architecture.drawio)

<a name="proof"></a>

## 09　Which claims survive verification?

![Separate equivalence scopes for DOT, DMA, bridge and native LPU](09-evidence.svg)

The [VCS snapshot](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/uvm_tb/vcs/snapshot_dot_dma.json) binds test names, seeds and log digests to a manifest. Its tests were selected at `f9de6f3` with the three updated RTL files identified by the [regression receipt](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/regression_dot_dma.json). [Suite totals](suites.csv) separate the 137 positive cases from 23 deliberate faults. The unsupported-kernel warning fails the strict warning gate. The historical FP32 mismatch remains unresolved.

The [ASAP7 DOT check](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md#engine-level-asap7-equivalence) compares the successor function and outputs using 161 physical registers and three duplicate sign relationships. A changed successor bit failed as expected. The independent native cluster [LPU check](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/native_lpu_increment.json) gained 1,620 proved pairs but timed out. Among the 9,866 open pairs, 6,129 are product bits, 3,054 are `pe_prod16` bits, 680 are registers and three are ports. These counts cannot be pooled with the outer proof.

[SVG](09-evidence.svg)

<a name="layers"></a>

## 10　Read the layer maps

![Four views of M2 through M9 global routing guides on the same scale](10-metals.png)

All maps use the same 960 × 960 grid. The two grouped views sum per-layer counts before taking the mean over each 3 × 3 display bin. Each scale clips at 18. The [layer table](guides.csv) includes M1 for bookkeeping. The four panels and the cover omit M1. For M2 the count of covered cells including multiplicity is 7,034,913. Dividing by 921,600 gives 7.63.

The independently mapped native cluster contains 944 predictive SRAM macros. Its [three isolated matrix storage definitions](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/NATIVE_BANKS.md#matrix-sram-partitions) represent 288 instances. The buffered instruction bank met the partition checks. Both MEM definitions missed timing. These measurements exclude parent wires and clocks and belong to a different design from the one shown here.

[SVG](10-metals.svg) · [PNG](10-metals.png)

<a name="trials"></a>

## 11　Why keep the two-net repair?

![Nine full-chip global-route trials with setup, hold and slew results](11-slack.svg)

The [nine global routes](routes.csv) share one reduced top, 1,200 ps core and 2,400 ps host constraints. The initial SS hold slack was −685.0477 ps. Reset repair recovered SS recovery slack from −208.0434 to +344.8857 ps. The added data delay helped hold at the cost of setup. The leaf change brought both hold checks above zero.

`shortA` and `polishA` both start at `leafA`. `focusA` and `polishB` both start at `polishA`. The last two use the same six drive buffers. Shortening weight chains 84–87 from 26 to 14 stages in `focusA` improves TT/SS setup by 44.0448/39.9609 ps relative to `polishB`. Rerouting contributes to the difference. Compared with the parent, it leaves 11 slew violations instead of one. [Replay procedure](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md#directed-placement-and-route)

[SVG](11-slack.svg)

<a name="paths"></a>

## 12　Where is the delay?

![Split path delays and maximum-delay endpoints by launch register](12-paths.svg)

The SS weight input arrives at 152.6160 ps. It reaches the last delay-buffer output at 898.9365 ps and the capture pin at 4,164.4912 ps. The remaining interval is 3,265.5547 ps. Against the 1,940.1947 ps required arrival, the slack is −2,224.2965 ps using the rounded values. The report gives −2,224.2964 ps. The [timing intervals](intervals.csv) use data-pin times. They exclude setup checks and clock skew from the segment lengths.

Only the worst reported launch at each nonpositive endpoint is counted. At SS the DMA overlap and IMEM row-hit categories cover 43,191 of 60,868 endpoints. Changing either driver can expose alternate paths. These counts cannot predict recovered slack. [Source audit](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/synth/dc_fm_openroad/chip_routed_launches.py) · [Detailed results](https://github.com/docluka77/groq-lpu-lpx/blob/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916/docs/DOT_DMA_INTEGRATION.md#what-limits-the-routed-chip)

[SVG](12-paths.svg)

## Citing the results

Please identify the repository, commit, figure number and design profile. The SVG text and shapes are editable. Figures 1 and 10 embed raster density maps. The four draw.io views and their FigureSpec files describe the architecture nodes and connections. This publication excludes model weights, simulator workspaces, physical databases and PDK files.

[ISCA 2020](https://doi.org/10.1109/ISCA45697.2020.00023) · [ISCA 2022](https://doi.org/10.1145/3470496.3527405) · [NVIDIA Groq 3 LPX](https://developer.nvidia.com/blog/inside-nvidia-groq-3-lpx-the-low-latency-inference-accelerator-for-the-nvidia-vera-rubin-platform/) · [MIT](../../LICENSE)
