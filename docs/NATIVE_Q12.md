# Native 144-bit execution of five Stories260K blocks

[Compiler](../compiler/groq_native_layer.py) · [RTL top](../rtl/groq_native_cluster.sv) · [Testbench](../uvm_tb/vcs/native_layer/tb.sv) · [Measured counts and trace hashes](native_schedule_layer.json) · [Integer contract and FP32 metrics](STORIES_FULL_VLIW.md)

The native build loads a sparse program of eight 144-bit slots per issue row.
The native [fetch unit](../rtl/groq_native_imem.sv) shares one PC, one
delay counter and one halt bit across the eight slots. The [build manifest](../uvm_tb/vcs/native_layer/dut.f) excludes
both `groq_story_layer` and the earlier `groq_vliw_layer` interpreter.
There is no layer opcode. All outer-program immediates are zero. Trace tags
leave through a debug port with no path back to arithmetic or sequencing.

## Execution path

```text
                 32,768 rows × 8 logical slots × 144 bits
                                     │
                         SRAM response → issue register
                                     │
                  ┌──────────────────┼─────────────────┐
                  │                  │                 │
      MEM_W read + address      MXM_W issue       MEM_E store tag
                  │                  │                 │
      SXM pass / swap i xor 1        │                 │
                  │             linear32 DMA           │
       VXM Q12 pipeline         8 LPU kernels          │
                  │             head_reduce            │
                  └──────────────────┴─────────────────┘
                                     │
                       scratch rows / residual
                         ↕                 ↕
             four SECDED MEM slices    host readout
```

Q12 is a project ISA extension, precision field 8, with sixteen signed
32-bit lanes. It uses the original instruction packing and the
[32-bit parameterization of SXM](../rtl/groq_sxm_slice.sv). The new
[VXM arithmetic lane](../rtl/groq_vxm_q12_lane.sv) executes beside the
original byte-oriented LPUs. The unmodified 8-bit VXM alone cannot run this
program. These results apply to the cluster design. They do not establish
compatibility with a vendor ISA or integration into `groq_lpu_chip_top`.

| Resource | Native field and function |
|---|---|
| MEM_W · slot 1 | READ_EAST fetches a 16-lane vector. STRIDE_CFG sets an absolute range. The 16-bit address packs file, layer, row and vector index into 4, 3, 4 and 5 bits. Length masks tails. Stride selects the head, parameter set or matrix K chunk. |
| SXM · slot 2 | PASSTHROUGH or BUTTERFLY_SWAP with mask 1. The registered neighbor feeds the signed sine product, the original lane the cosine product. |
| VXM · slot 3 | REDUCE_SUM accumulates squares or Q·K. RMSNORM_RED multiplies by learned gamma and divides by the row root. VFMA rotates Q and K. SOFTMAX_EXP generates masked weights and a denominator. VMUL forms each weighted V component before normalization. SWIGLU rounds the SiLU product before Up. MAX_ELEM and QUANT_CLIP pack dynamic INT8 inputs. VADD executes residuals. |
| MXM_W · slot 4 | SYSTOLIC_EXEC reserves the [linear32 kernel](../compiler/groq_linear_vliw.py). The eight LPUs execute its 256-row slice image, including VXM byte extraction, NIM and return SRAM. Return DMA and reduction drain before the next issue. |
| ICU · all slots | NOP_DELAY fences dependent groups, HALT ends the range. Slot 5 carries optional stage tags. No precision-15 controller commands occur. |
| MEM_E · slot 7 | WRITE_EAST supplies destinations, READ_WEST drains an accepted word. The ICU stalls on backpressure. Slots 0 and 6 are idle on the outer program's data rows. |

The operand files have fixed roles. In particular, output destinations
distinguish score, square-sum and context reductions. The kernel still uses
its hardware DMA, reservation and return machinery. Software schedules
the layer operations and the tile instruction image. This is a specialized
five-block compiler and a two-level tile execution path.

### Numeric and storage details

* A row contains four 16-lane vectors at width 64. FFN packing masks the
  last four lanes of the eleventh vector. Down accumulates three K chunks
  and uses a single scale conversion after the third. Output skips padding.
* The [integer square root](../rtl/groq_q12_root.sv) consumes four bit pairs
  per registered stage. The [divider](../rtl/groq_q12_div.sv) accepts one
  signed 64-bit numerator and unsigned 32-bit denominator per cycle,
  rounds half away from zero and flags a zero denominator or overflow.
  Both pipelines have eight stages. They replace variable combinational
  division and square root for normalization.
* [Exponent addressing](../rtl/groq_q12_exp.sv) takes two stages and uses
  the row maximum and a causal mask. Zero mass, stale row/head tags and a
  missing mass are errors. Within each head the compiler issues
  NOP_DELAY(1) after the last Q·K and NOP_DELAY(2) after EXP. Each
  delay consumes one issue cycle plus the programmed count. The last
  score commits at +3. EXP reads it at +4, one cycle after its own
  issue. The first VMUL reads mass four cycles after EXP issues.
* A [KV entry](../rtl/groq_native_kv.sv) holds 8 rotated K and 8 unchanged
  V lanes across four 128-bit `groq_mem_slice` instances. Each has four
  128-row banks with SECDED. The physical bank selects the head pair.
  Layer and absolute position address the row. An append resets the ICU
  while retaining KV. Replacing weights or the matrix kernel invalidates it.
* CFG space 0 now takes **banked.hex** (25,601 × 128-bit writes).
  The baseline parameters.hex remains an audit artifact. Do not load it
  into the new RTL. The binary addresses changed. Recompile the program
  and parameter image together. Spaces 1 and 2 keep their original layout.

## Storage visible after RTL lowering

[Bank map, memory tests and DC/Formality](NATIVE_BANKS.md)

The native ASAP7 build uses synchronous 1RW banks for the 4.5 MiB outer
program, 36 KiB linear kernel, weights, gains, embeddings and nonlinear
tables. The kernel reserves 256 live rows per slot out of each 2K page.
On a wait at row 32 the kernel fetch address also holds. Registered SRAM
outputs arrive alongside SXM. The exponential lookup takes its address
from the first exponent stage, keeping its original result latency.
There is no asynchronous CFG or instruction array in this profile.

The 62 local [operand register groups](../rtl/groq_native_rows.sv) retain
combinational reads and synchronous writes. Each group stores 16 tokens
by 16 lanes. Fifty groups are 32 bits wide per lane and twelve use 8 bits,
for 434,176 data bits. This reduces the scope of each write decoder. These
are not SRAM macro instances. Matrix returns update both halves of a
32-column tile in one cycle. The UVM observer reads the same storage
hierarchically and has no separate expected-value memory in the datapath.

### Historical port census at `5f0cd8c`

[Port counts and RTLIL digest](native_memory_ports.json) · [Extractor](../synth/dc_fm_openroad/native_memory_ports.py)

Yosys 0.53+81 retained the hierarchy, folded expressions, collected the
memory ports and removed unused logic. Across the cluster, `stat` reports
471,324 generic cells, including 326 `$mem_v2` cells. These counts precede
technology mapping. They are unsuitable for estimating die area.

| Logical array | Rows | Bits per row | Async read ports | Write ports |
|---|---:|---:|---:|---:|
| Outer program · image | 32,768 | 1,152 | 8 | 2 |
| Matrix program · compiled.code | 2,048 | 144 | 8 | 1 |
| Parameters and lookups · cfg | 25,437 | 128 | 105 | 1 |

The old port counts above were measured before the split into banks.
They are preserved to make the design change auditable.

## Fetch and issue

The native outer program uses lockstep rows. A request selects the same
15-bit row in eight synchronous banks. After two fill clocks, a register
holds all eight returned words for issue while the following row is in
flight. A blocked issue repeats the pending read because the macro can
invalidate its output when disabled. The PC advances once per completed
row. A dispatched timer continues to count during output backpressure.
Divergent opcodes, mismatched delay counts and unsupported control flow
raise a fault before issue. Independent-PC programs still use the
[general ICU](../rtl/groq_icu_slice.sv) inside the LPUs.

The compiler puts NOP_DELAY in each slot of the producing vector row.
The vector runs once. The counter covers the following idle clocks.
Removing 1,366 dedicated delay rows saves 6,830 host writes. The first
schedule preserves the original wait intervals. On the full input the
two fill clocks and one additional blocked output clock cost three
busy cycles compared with [31257a8](native_layer_measured.json).
In the split run two launches add four fill clocks.

Run `bash uvm_tb/vcs/native_sram/run_prefetch.sh "$run/control"` with
the ASAP7 platform configured. The directed test checks reset, replay
under stall, sparse clearing, illegal rows and delays through 65,535.
The second test checks 32,768 rows and 262,144 slot words with the
functional macro model. Both are RTL tests.

## Scheduling reduction consumers

The compiler schedules the read of each operand at the stage that
consumes it. Four independent vectors separate each embedding from
its first reduction. QUANT_CLIP reads the running peak three clocks
after issue, so a gap of one issue clock after MAX is sufficient.
For a window of N tokens, the last SUM for the first token issues at
clock 3, the root writes at 14 and the first divide samples at
4N + wait + 3. Strictly later sampling needs max(0, 12 − 4N) idle clocks.
The same spacing holds for later tokens. The compiler test reconstructs
these clocks for window sizes 1, 2, 3 and 16 and shifted start positions.

| Native schedule | Full busy clocks | Split busy clocks | Full IMEM writes |
|---|---:|---:|---:|
| [31257a8](native_layer_measured.json) | 83,946 | 145,856 | 104,110 |
| [Fused delay fields](native_prefetch_layer.json) | 83,949 | 145,860 | 97,280 |
| [Stage-aware reads](native_schedule_layer.json) | 83,750 | 145,536 | 97,187 |

The final VCS runs each include 64 blocked output clocks. Host loading
is separate. The prefix and append images require 89,660 and 8,312
writes. All three raw traces match the archived files byte for byte.

## Measured verification

VCS X-2025.06-SP1 and UVM 1.2 ran the complete native cluster against
the ASAP7 functional memory model on node02, CPU 21, one job, one nested
library thread and no GPU. The compiler issued the same tile and attention
counts. The receipt reconstructs all 25,437 original parameter records
from the physical image before comparing their digest with the baseline.
Trace hashes for all three seeds matched the previous implementation.

| Seed | Input | Issued rows | MXM tiles | Transfers committed | KV reads / writes | Busy cycles | b13fb09 cycles |
|---|---|---:|---:|---:|---:|---:|---:|
| 9710 | A, full | 18,977 | 115 | 44,160 | 5,440 / 320 | 83,750 | 64,318 |
| 9711 | A, 15 + 1 | 19,154 | 230 | 88,320 | 5,440 / 320 | 145,536 | 125,521 |
| 9712 | B, full | 18,977 | 115 | 44,160 | 5,440 / 320 | 83,750 | 64,318 |

The [first native schedule](https://github.com/docluka77/groq-lpu-lpx/blob/d17c114/docs/native_layer_measured.json)
waited for all eight context quotients to retire before starting the next
head. VMUL captures the value at issue and reads the denominator at +3.
The next head can fetch KV immediately, as its earliest mass write is
later than that read. Tagged results retire at +11. One long drain per
layer protects the next projection. The [schedule test](../uvm_tb/vcs/native_layer/test_program.py)
checks these dependencies and 635 overlapping head transitions per full run.

| Schedule | Full A / B | A, 15 + 1 | Full host IMEM writes |
|---|---:|---:|---:|
| d17c114 | 95,553 | 157,521 | 109,190 |
| Overlap | 84,093 | 146,161 | 104,110 |
| Reduction | 11,460 cycles (11.99%) | 11,360 cycles (7.21%) | 5,080 |

The overlap row above is the `5f0cd8c` baseline. The `31257a8` schedule
tightened the remaining fixed fences from 4/12 to 2/10 delay ticks. A
producer at cycle t commits at t+3 or t+11. The delay word itself costs
one clock, so the earliest consumers issue at t+4 or t+12. The resulting
busy-cycle savings are 147 for full and 305 for split. Each full pass
at that revision includes 63 blocked output cycles and split includes 64. Host loading
is excluded and now takes 164 additional parameter writes. Explicit vector issue and drain
fences cost additional cycles. The 15 + 1 run still reserves two complete
sets of matrix tiles. No hardware clock rate is inferred from simulation.

The independent PyTorch oracle matched **374,592/374,592** integer values
across the three runs. Each trace also matched its archived b13fb09 SHA-256
and the original server file byte for byte. The split run reused no prefix
IDs and passed record comparison after reordering. The bench compares actual
SRAM outputs with observed writes. It counts one 512-bit KV entry per read
or write. Two prompts and a repeated split are the extent of the data set.

Seed 9713 rejected a cold append. Seed 9714 removed the VXM exponential
slot and the first consumer faulted. The additional deterministic compiler
tests check the inverse physical layout, lane order, reserved fields and
rejection of divergent per-layer tables. This banked replay covers the
five native cases. The broader suite below belongs to the earlier revision.

[Banked replay evidence](native_replay_banked.json) records the actual
ASAP7 model and CFG hashes. VCS compiled the native manifest without
warnings. Verilator 5.037 checked the 39-module build with `-Wall`.
Yosys 0.53+81 with slang reported zero errors and zero warnings during
AST compilation. Neither result implies a clean DC log or completion of
the historical RTLIL connectivity check on this revision.

### Banked replay and compatibility tests

[Measured per-seed results and trace hashes](native_regression_measured.json)
cover two runs of the four-suite verifier on node02. VCS X-2025.06-SP1
and UVM 1.2 compiled all five builds with zero compiler warnings or
errors. Each verification matrix passed 8 positive and 5 named fault
cases. There were 18 simulator invocations in total. The two native
SRAM configurations ran five cases each and shared the same eight
compatibility results. All jobs used CPU 61, one worker and single-thread
host libraries.

| Build | Positive | Expected faults | Observation |
|---|---:|---:|---|
| Native, predictive ASAP7 | 3 | 2 | 374,592 integers matched |
| Native, functional IHP SG13G2 | 3 | 2 | 374,592 integers matched with 776 macro models |
| Legacy layer | 3 | 2 | Same three traces, each 1,856 records |
| Linear VLIW | 1 | 1 | 1,024 dots, 768 issues and commits, missing transport detected |
| Q12 pipeline | 1 | 0 | 3,219 accepted inputs, 656 expected arithmetic flags |

The three layer builds used the same prompts and reference values.
The native and legacy programs have different command streams. Their
output traces match byte for byte. Reusing the eight compatibility
results avoids counting duplicate runs. The scope is the native-layer
regression matrix. Other project suites are outside this measurement.

With the two [macro replay directories](NATIVE_BANKS.md#whole-layer-ihp-functional-replay)
and a fresh compatibility output directory, run the verifier twice.

```bash
python3 -B uvm_tb/vcs/run.py --out "$compat" --jobs 1 q12_pipeline linear_vliw full_layer_vliw
python3 -B uvm_tb/vcs/native_layer/verify_regression.py "$asap7_run" "$compat"
python3 -B uvm_tb/vcs/native_layer/verify_regression.py "$ihp_run" "$compat"
```

### Prior checks at `5f0cd8c`

Verilator 5.037 development revision
`v5.036-117-gcfbcfd913` reported zero warnings and errors on the native
hierarchy with the command below. VCS compilation also reported zero warnings.
Yosys 0.53+81 (86282027c) with the slang frontend also reported zero
errors and warnings compiling the AST for both native and legacy tops.
The repository's existing source pragmas remain in place. No new lint waivers
were added. The system Verilator 5.018 lacks default-port support.

The [pipeline test](../uvm_tb/vcs/q12_pipeline/tb.sv) with seed 9720
accepted 3,219 transactions. These included a burst of 1,024 consecutive
inputs, followed by traffic with bubbles. The scoreboard checked results
and cycle alignment against Python integer arithmetic, including 656
expected exception flags. The burst tests the arithmetic units in isolation.
The layer program still uses explicit drain delays.

[DC and Formality](NATIVE_Q12_LEC.md) passed 94,629 points across nine
standalone blocks. See the separate pre-map warnings, FM-399 audit and
scope limits before interpreting this as synthesis evidence.

### Historical four-suite replay at `5f0cd8c`

The [regression verifier](../uvm_tb/vcs/native_layer/verify_regression.py)
compares the complete measurement files and traces. It requires the
specific fault site for each negative test and rejects missing cases.
VCS X-2025.06-SP1 compiled all four manifests without warnings.

| Suite | Passed | Expected faults | Checks |
|---|---:|---:|---|
| native_layer | 3 | 2 | Two texts, 15 + 1 retention, cold append and missing EXP |
| full_layer_vliw | 3 | 2 | Same inputs with the prior layer interpreter |
| linear_vliw | 1 | 1 | 1,024 signed dots, 768 commits, missing NIM send |
| q12_pipeline | 1 | 0 | 3,219 accepted vectors with 656 expected arithmetic flags |

The two layer suites cover the same 374,592 comparisons. Each of the
three native traces was byte-identical to its compatibility trace. Each
suite also matched its own saved program hashes and busy-cycle counts.

### Historical full structural check at `5f0cd8c`

The [frontend runner](../synth/dc_fm_openroad/run_native_front.sh) checked
the complete native manifest on logical CPU 46. DC analyzed 26 files with
one VER-329 diagnostic. The final strict Verilator runs covered 36 source
modules on the native path and 30 on the earlier path. Both passed with
zero warnings and errors. With `SYNTHESIS` defined, the Yosys slang build
reported zero errors and warnings. Yosys retained hierarchy, optimized
expressions and collected the memories. Its `check -assert` pass examined
**4,799 elaborated modules** and reported **0 problems**. This count
includes instance-specific copies. The check looks for combinational loops,
conflicting drivers and used wires without a driver. The frontend run took
1,073.57 user CPU seconds and 13.11 system CPU seconds, with a reported
peak of 5,666.05 MB for Yosys. These are tool costs, separate from target
cycles or physical performance.

An earlier 20-minute diagnostic timed out. In the completed run, the
original wrapper looked for slang's status in the line-buffered Yosys
log and exited 1 after Yosys had finished. Slang writes the line to the
console. The corrected verifier read both saved logs and checked the
RTLIL module count and SHA-256 of the inputs. Offline verification
returned 0. All checks used the original RTL. No warning filters were
added. See the [separate DC and FM diagnostics](NATIVE_Q12_LEC.md).

## Replay

Set `STORIES_MODEL` to the checkpoint and tokenizer directory described in
[the baseline](STORIES_FULL_VLIW.md). Use unused Linux paths for `RUN` and
`IMAGES`, and put the indicated Verilator build on PATH.

```bash
set -eu
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
python3 -B compiler/groq_native_layer.py "$IMAGES"
python3 -B uvm_tb/vcs/native_layer/test_program.py
verilator --lint-only -Wall -j 1 --top-module groq_native_cluster -f uvm_tb/vcs/native_layer/dut.f
yosys -m slang -p "read_slang --single-unit -j 1 --top groq_native_cluster --ast-compilation-only $(xargs < uvm_tb/vcs/native_layer/dut.f)"
python3 -B uvm_tb/vcs/run.py --out "$RUN" --jobs 2 native_layer full_layer_vliw linear_vliw q12_pipeline
python3 -B uvm_tb/vcs/native_layer/verify_regression.py "$RUN"
python3 -B uvm_tb/vcs/native_layer/receipt.py "$RUN/native_layer" > "$RUN/receipt.json"
```

For synthesis frontend and connectivity checks, use a fresh absolute
directory in `FRONT`. Set `VERILATOR` if the selected build is outside
PATH. Preserve the logs and RTLIL together for offline verification.

```bash
flow=synth/dc_fm_openroad
bash "$flow/run_native_front.sh" "$FRONT"
bash "$flow/run_native_front.sh" --verify "$FRONT"
# The legacy port census extractor is specific to 5f0cd8c.
```

For the native SRAM regression use a new `BANKED_RUN` and the external
platform model. The two memory modes are mutually exclusive.

```bash
python3 -B uvm_tb/vcs/run.py --out "$BANKED_RUN" --jobs 1 \
  --asap7-sram "$ASAP7_PDK/verilog/fakeram7_2048x39.v" native_layer
python3 -B uvm_tb/vcs/native_layer/receipt.py "$BANKED_RUN/native_layer"
verilator --lint-only -Wall -j 1 --top-module groq_native_cluster -f uvm_tb/vcs/native_layer/dut.f >"$BANKED_RUN/lint.log" 2>&1
yosys -m slang -p "read_slang --single-unit -j 1 --top groq_native_cluster --ast-compilation-only $(xargs < uvm_tb/vcs/native_layer/dut.f)" >"$BANKED_RUN/slang.log" 2>&1
python3 -B synth/dc_fm_openroad/native_replay_audit.py "$BANKED_RUN" \
  "$ASAP7_PDK/verilog/fakeram7_2048x39.v" "$BANKED_RUN/lint.log" "$BANKED_RUN/slang.log"
```

The Python API is `compiler.groq_model_compiler.compile_native_stories260k`.
Program records are a hexadecimal word address followed by 36 hexadecimal
digits. Address = 8 × PC + slot. Write slot 0 first to clear unused banks
for that row. Keep the weight and kernel images intact between prefix and
append. The legacy compiler entry point remains available for comparisons.
