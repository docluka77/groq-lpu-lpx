# Groq LPU / TSP & NVIDIA Groq 3 LPX

[简体中文](README.zh-CN.md) · [Physical design guide](docs/imem/README.md) · [Zoomable layout PDF](docs/imem/placement.pdf) · [18-page atlas](docs/imem/imem-atlas.pdf) · [Model execution](docs/model/README.md) · [Eight slices](docs/streaming/README.md) · [Quick start](#quick-start)

This independent SystemVerilog and compiler project studies tensor streaming processors. Follow a 1,152-bit instruction row from eight 144-bit memory slots into the instruction control unit (ICU), then compare the gate replay with the routed timing paths.

**One slot meets both timing checks at 2 ns in TT and SS. With eight slots and the ICU, gate replay reads all 262,144 words correctly while parent setup and hold still fail.** The figures use the predictive ASAP7 platform and parasitics estimated after global routing. Detailed routing and sign-off remain open.

[![Eight 144-bit slots surround the ICU logic](docs/imem/01-parent.svg)](docs/imem/README.md#layout)

[Zoom into the placement and ICU](docs/imem/placement.pdf) · [Measurements and reproduction](docs/imem/measurements.md) · [Path and gate traces](docs/imem/trace.md) · [Editable diagrams](docs/imem/architecture.drawio)

## Placement of eight slots and the ICU

Each slot divides 32,768 rows into 16 pages. Four 2,048 × 39 macros serve one page in parallel. The fourth contributes 27 bits. The eight instances share a single physical design and expand to **512 SRAM macros with 4.50 MiB of useful instruction storage**. The drawing respects instance coordinates and reflections. Red markers locate the 952 parent registers.

<details>
<summary>Inspect the address fields, SRAM array, slot path, flat layout, M2–M7 guides and clock distribution</summary>

[![One word spans four 39-bit SRAM columns](docs/imem/02-address.svg)](docs/imem/README.md#organization)

[![Sixteen pages form two physical rows](docs/imem/03-array.svg)](docs/imem/README.md#organization)

[![The page register limits single-slot setup](docs/imem/04-leaf.svg)](docs/imem/README.md#organization)

[![Flat and hierarchical maps expose different nets](docs/imem/05-partition.svg)](docs/imem/README.md#partition)

[![Where the routing guides concentrate](docs/imem/06-guides.svg)](docs/imem/README.md#partition)

[![The same root feeds two very different arrivals](docs/imem/07-clocks.svg)](docs/imem/README.md#clocks)

</details>

## Dual-corner timing at 2 ns

Parents A and B start with the same legal placement and constraints. An extra repair before clock synthesis in B inserts 12,707 buffers. Both runs have zero global overflow. SS setup slack improves by 807.8183 ps while hold slack deteriorates by 98.9453 ps. The repaired parent still has 2,721 slew violations.

[![A passing slot still leaves the parent short of 2 ns](docs/imem/09-slack.svg)](docs/imem/README.md#repair)

The worst setup path starts at opcode bit `data_o[138]` of slot 1 and ends at `fault_o`. At SS the data arrives at 7,972.3926 ps against a requirement of approximately 1,800 ps. Orange regions show global guides for the nets on this path.

[![Slot 1 opcode bit 138 reaches the fault output late](docs/imem/10-setup.svg)](docs/imem/README.md#setup)

<details>
<summary>Inspect the repair sequence, enable-to-register hold path and electrical violations</summary>

[![The extra repair changes the parent network](docs/imem/08-repair.svg)](docs/imem/README.md#repair)

[![Enable reaches the ICU before its hold window closes](docs/imem/11-hold.svg)](docs/imem/README.md#hold)

[![Slew violations persist even at zero overflow](docs/imem/12-electrical.svg)](docs/imem/README.md#hold)

</details>

## Power cost of the extra repair

Parent vectorless power estimates rise from 18.0419 to 20.3063 mW at TT and from 14.5181 to 16.3095 mW at SS. **Parent reports exclude logic and SRAM power inside the eight slots.** The figure separates these estimates from the single-slot and flat IMEM reports.

[![What the macro power column actually covers](docs/imem/14-scope.svg)](docs/imem/README.md#power)

<details>
<summary>Compare internal, switching and leakage power across the two corners</summary>

[![Repair trades higher parent power for setup margin](docs/imem/13-power.svg)](docs/imem/README.md#power)

</details>

## The first page crossing in gate replay

VCS uses a 10 ns test clock and default cell delays without SDF. Row 2,047 issues a delay instruction. Two idle cycles and one testbench stall follow. When row 2,048 becomes valid, slot 6 returns the correct 144-bit word.

[![A page crossing takes two delay cycles and a stall](docs/imem/16-wave.svg)](docs/imem/README.md#gate)

<details>
<summary>Inspect the earlier mismatch, five replay outcomes and the remaining sign-off work</summary>

[![Which combinations pass the full memory sweep?](docs/imem/15-gates.svg)](docs/imem/README.md#gate)

[![The old flat read returned the preceding slot word](docs/imem/17-bits.svg)](docs/imem/README.md#gate)

[![Global routing and gate replay answer different questions](docs/imem/18-evidence.svg)](docs/imem/README.md#scope)

</details>

The [physical experiment](https://github.com/docluka77/groq-lpu-lpx/commit/579bc1b84f3b9eab2ee5a7623de2dfdc3bf8f8cc) is archived at [`31257a8`](https://github.com/docluka77/groq-lpu-lpx/tree/31257a80bb4d1bd2ad085560130c272dd2a698b1). The [1,200 ps reduced-memory SoC study](#verification-and-timing) and the [model accuracy tests](docs/model/measurements.md) use different top levels and test fixtures.

## From real checkpoints to eight-chip execution

[简体中文](README.zh-CN.md) · [Model execution](docs/model/README.md) · [20-page PDF](docs/model/decoder-atlas.pdf) · [Editable diagrams](docs/model/architecture.drawio) · [Measurements](docs/model/measurements.md) · [Reproduce the model runs](docs/model/measurements.md#reproduction) · [Quick start](#quick-start) · [Engineering branch](https://github.com/docluka77/groq-lpu-lpx/tree/rgsver/uvm-regression)

**How far does a real model run in RTL?** This independent SystemVerilog project runs five Stories260K decoder blocks with a 144-bit instruction format and eight LPU instances. A host step connects the final hidden state to a separate RTL vocabulary head. Larger Qwen2.5 checkpoints exercise selected query projections.

[![From a checkpoint to 512 vocabulary logits](docs/model/01-model.svg)](docs/model/README.md#boundary)

| Execution path | RTL evidence | Host work |
|---|---|---|
| [Five decoder blocks](docs/model/README.md#boundary) | 16 positions, 640 head queries and 44,160 committed transfers in one prefill | Tokenize, quantize, compile, load and compare |
| [Vocabulary head](docs/model/README.md#head) | 16,384 integer logits across two runs, 32/32 top IDs match FP32 | Final RMSNorm and INT8 packing between simulations |
| [Qwen2.5-7B](docs/model/README.md#qwen) | 64 output rows of layer 0 Q, full K = 3,584 across four images | Combine partial dots, rescale each image and compare with FP64 |

The diagrams use [`76c12f1`](https://github.com/docluka77/groq-lpu-lpx/tree/76c12f147dd09ace9363447ae41366991a01dcf5). The instruction format and measured cycle counts describe this implementation. [Public architecture references](#research-context) and [physical timing](#verification-and-timing) have separate evidence.

<details>
<summary>Inspect scheduling, attention, KV reuse, per-layer error and Qwen projections</summary>

## Two levels of 144-bit scheduling

The outer program issues **20,343 rows in 83,946 busy cycles**. At busy cycle 5,313, PC 2792 issues `300070081808000000000000000000000000` in slot 3. Three companion slots read, route and store the operands. Each projection launches an inner program that partitions a weight tile across eight logical chips.

[![Four words issue together at outer PC 2792](docs/model/03-machine.svg)](docs/model/README.md#schedule)

<details>
<summary>Inspect both program images, block timing, chip transfers and the first query coordinate</summary>

[![Two instruction images drive different levels](docs/model/02-images.svg)](docs/model/README.md#schedule)

[![Five blocks occupy 83,946 busy cycles with I/O](docs/model/04-time.svg)](docs/model/README.md#schedule)

[![Eight chips split one 64 × 32 weight tile](docs/model/05-kernel.svg)](docs/model/README.md#kernel)

[![Reconstructing one query coordinate on chip](docs/model/06-projection.svg)](docs/model/README.md#kernel)

</details>

## Eight query heads and four KV groups

At position 15, the first query pair rotates from `(−854, 3280)` to `(−1484, −3047)`. Heads 0 and 1 then read the same keys and values. Their largest weights fall on **positions 7 and 13**, respectively.

[![Every attention head, every visible position](docs/model/09-attention.svg)](docs/model/README.md#attention)

<details>
<summary>Trace RoPE, KV group selection, score scaling and all 16 contributions to context lane 0</summary>

[![Four frequencies rotate the eight lanes of Q0](docs/model/07-rope.svg)](docs/model/README.md#rope)

[![Eight query heads share four key–value banks](docs/model/08-groups.svg)](docs/model/README.md#attention)

[![A 16-key softmax in integer arithmetic](docs/model/10-softmax.svg)](docs/model/README.md#attention)

[![How one context lane becomes −512](docs/model/11-context.svg)](docs/model/README.md#attention)

[![A cache read returns eight K and eight V lanes](docs/model/12-cache.svg)](docs/model/README.md#cache)

</details>

The split run preserves all fifteen prefix positions. It reads the cache 640 times during append, including 600 historical entries. The same 115 fixed-size matrix tiles launch again for one new position. The measured append cost is **63,570 busy cycles**.

[![Appending one token still launches 115 tiles](docs/model/13-append.svg)](docs/model/README.md#cache)

## SwiGLU and layer checks

The 172-coordinate feed-forward path uses eleven 16-lane groups. The final group has twelve live lanes. Three K chunks feed the down projection before one scale conversion and the residual add. At coordinate 0 the measured partials sum to 4,310. Scaling gives 260 and adding the skip value −26 gives **234**.

<details>
<summary>Inspect the two rounding points in SwiGLU and the three partial sums for Down</summary>

[![SwiGLU processes 172 coordinates in eleven groups](docs/model/14-swiglu.svg)](docs/model/README.md#ffn)

[![Three inner products, one conversion to Q12](docs/model/15-down.svg)](docs/model/README.md#ffn)

</details>

All **124,864 integer observations** matched the dense reference in each of three runs. The full and split runs use the same prompt. Against the independent FP32 model, final residual cosine is 0.9995822 for prompt A and 0.9994906 for B.

[![Exact integer agreement and FP32 drift](docs/model/16-layers.svg)](docs/model/README.md#checks)

The vocabulary test consumes the actual block-4 readback after host normalization and packing. For the first sequence, which ends in “Lily.”, RTL selects **token 338, “She”**. For the second, which ends in “look”, it selects **token 299, “ing”**. Both tests predict one step at fixed input positions.

[![A separate RTL test ranks all 512 token IDs](docs/model/17-vocabulary.svg)](docs/model/README.md#head)

## Qwen2.5 on the eight-chip cluster

Four programs span the input width of selected Qwen2.5-7B query weights. Their **2,892 execution cycles** exclude loading and host reduction. The measured 47.11 dB SQNR applies to 256 projected values from raw embedding rows.

<details>
<summary>Compare six checkpoints and decode the first three Qwen2.5-7B readbacks</summary>

[![Six checkpoints, one projection per checkpoint](docs/model/18-models.svg)](docs/model/README.md#qwen)

[![Three readbacks recover a 16-term dot product](docs/model/19-qwen.svg)](docs/model/README.md#qwen)

</details>

[![Four K ranges reconstruct one output coordinate](docs/model/20-overlays.svg)](docs/model/README.md#qwen)

[Cycle and word ledger](docs/model/trace.md) · [All layer metrics and test conditions](docs/model/measurements.md) · [Chinese model guide](docs/model/README.zh-CN.md)

</details>

## Eight slices and stream programs

[Architecture and execution](docs/streaming/README.md) · [18-page PDF](docs/streaming/stream-program.pdf) · [Editable diagrams](docs/streaming/architecture.drawio) · [All 273 cycles](docs/streaming/trace.md)

**What does it take to move one signed dot product from SRAM to a second chip?** This independent SystemVerilog implementation follows a compiler-generated instruction through eight spatial positions. A VCS trace connects each hop to a real 128-bit value, from the local read at cycle 19 to peer readback at cycle 45.

[![Eight positions share a bidirectional stream fabric](docs/streaming/01-spatial.svg)](docs/streaming/README.md#spatial)

The **144-bit ISA** and the timing below belong to this project. The [six stream-program runs](docs/streaming/measurements.md) use [`8566f04`](https://github.com/docluka77/groq-lpu-lpx/tree/8566f0448f83d63ff3b850439c67c897e73e0e3b). The separate [physical and model atlas](docs/atlas/README.md) covers attention, verification and the open 1,200 ps timing target.

<details>
<summary>Follow the westbound planes, chip-to-chip transfers and gate power measurements</summary>

## From a machine word to a signed integer

At PC 4, MXM W issues `400004001003000000000000000000000017`. The instruction selects eastbound channel 2 and returns the low bytes on westbound channel 1. The last four hex digits encode the trace tag `0x0017`, or 23.

[![Six operations on the path to one readback](docs/streaming/03-decode.svg)](docs/streaming/README.md#schedule)

<details>
<summary>Inspect the compiler, all eight program counters and the double-buffered matrix unit</summary>

[![A static schedule becomes 64 instruction images](docs/streaming/02-compiler.svg)](docs/streaming/README.md#schedule)

[![Eight program counters across 273 cycles](docs/streaming/04-issue.svg)](docs/streaming/README.md#schedule)

[![A second bank loads while the first supplies weights](docs/streaming/05-banks.svg)](docs/streaming/README.md#matrix)

[![The first 256 weights and their activation vector](docs/streaming/06-matrix.svg)](docs/streaming/README.md#matrix)

</details>

The first column multiplies 16 signed byte pairs. The product register holds `0xFD6C` for row 1 because −20 × 33 = −660. The four addition levels give **−619** for column 0. Its 32-bit representation is `0xFFFFFD95`.

[![Sixteen products reduce to one signed delta](docs/streaming/07-reduction.svg)](docs/streaming/README.md#matrix)

VXM reads the snapshot and emits `95`, `FD` and `FF` in lane 0. The three planes retain the sign. In the separate SwiGLU workload, the same unit can emit **−128** on its byte port while preserving **−222** on the wider port.

<details>
<summary>Compare byte selection, round-to-even and SwiGLU across the sixteen lanes</summary>

[![One snapshot supplies three consecutive byte planes](docs/streaming/08-vector.svg)](docs/streaming/README.md#vector)

[![Halfway cases in the signed INT8 quantizer](docs/streaming/17-rounding.svg)](docs/streaming/README.md#vector)

[![Sixteen lanes share the same SwiGLU instruction](docs/streaming/18-swiglu.svg)](docs/streaming/README.md#vector)

</details>

## From westbound W3 to a peer

The NIM sees the first plane at t30. Chip 1 sees the same 128 bits on W15 at t45. The switch routes all eight sources concurrently in this program. A separate fault run recovers 64 bad frames in available slots.

[![Twenty-seven cycles from SRAM read to peer data](docs/streaming/14-flight.svg)](docs/streaming/README.md#fabric)

<details>
<summary>Follow both stream directions, all eight destinations, the 162-bit frame and CRC recovery</summary>

[![Where the first token meets each consumer](docs/streaming/09-fabric.svg)](docs/streaming/README.md#fabric)

[![Eight senders rotate three planes across eight receivers](docs/streaming/10-cluster.svg)](docs/streaming/README.md#fabric)

[![What travels beside the 128 payload bits](docs/streaming/11-frame.svg)](docs/streaming/README.md#link)

[![A corrupted frame returns in the next free slot](docs/streaming/12-recovery.svg)](docs/streaming/README.md#link)

</details>

The first four signed fragments sum to **−619 + 875 − 7,990 + 14,360 = 6,626**. The host reconstructs the partials from RTL readbacks and adds them. All 1,280 outputs match PyTorch in each of four runs.

[![Four signed fragments reproduce one PyTorch output](docs/streaming/13-reconstruct.svg)](docs/streaming/README.md#result)

## Timing the same workload

Three schedules run the same Stories260K projection inputs. With two MXMs, reducing the byte-plane interval from two cycles to one and using 920 dual-bank operations cuts the program from **366 to 273 cycles**. The cluster delivers **3.516 readback words per cycle** on average. This metric includes gaps between bursts.

[![The same 960 readbacks in 93 fewer cycles](docs/streaming/15-throughput.svg)](docs/streaming/README.md#rate)

The shorter run increases the estimated average power of chip 0’s west MXM from **4.398 to 5.703 mW**. Its estimated energy falls from **16.096 to 15.569 nJ**. The plots use measured switching activity and predictive ASAP7 cell models at a 10 ns testbench period. They exclude routing and the rest of the chip.

[![Higher MXM power, lower energy per program](docs/streaming/16-energy.svg)](docs/streaming/README.md#power)

[Power components and replay checks](docs/streaming/measurements.md#gate) · [Cycle-by-cycle ledger](docs/streaming/trace.md) · [Physical atlas PDF](docs/atlas/streaming-atlas.pdf) · [Physical diagrams](docs/atlas/architecture.drawio)

</details>

## Physical implementation and model archive

[![OpenROAD guide density and two-corner slack for the reduced single-superlane chip](docs/atlas/01-routing.png)](docs/atlas/README.md#route)

*Figure 1. OpenROAD global routing guides for a reduced single-superlane chip on predictive ASAP7. Warm colors mark more overlapping guide rectangles. The 1,200 ps core target still fails setup in both corners.*

| Question | Evidence | Scope |
|---|---|---|
| What runs on the model cluster? | [Five Stories260K decoder blocks](#one-attention-head) · 374,592 integer observations | Three native runs on an eight-LPU cluster |
| What did simulation check? | [48 suites](docs/atlas/suites.csv) · 137 positive cases and 23 detected faults | Archived VCS runs covering multiple testbenches |
| What limits the clock? | [Nine global routes](#verification-and-timing) · one slew violation on the retained route | A separate chip top with reduced storage |

> **Checkout guide.** `main` hosts this publication and an [earlier source tree](https://github.com/docluka77/groq-lpu-lpx/tree/f3cd4d52701f6dcc04840ee2d8d9a406255a0d89). This archive and its quick start use [`dcb5a37`](https://github.com/docluka77/groq-lpu-lpx/tree/dcb5a3799f81e9ad3220cc0bab0c62c3d5933916). Links in this section point to that revision. The native cluster and the physical chip use different tops.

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

## Citing the RTL and compiler

Use [CITATION.cff](CITATION.cff) for this implementation. Include the revision and workload, and identify the checkpoint or synthetic input generator used. See [third-party notices](THIRD_PARTY_NOTICES.md) for the architecture papers, model sources and ASAP7 cells.
