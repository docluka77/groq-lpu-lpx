# Five full-width Stories260K blocks on the eight-LPU RTL cluster

> [Native eight-slot execution](NATIVE_Q12.md) now runs the five Stories260K
> blocks without the earlier layer interpreter. All three traces match
> b13fb09. Read the [native measurements](native_layer_measured.json) for
> the new cycle counts and KV transfers.

[Compiler](../compiler/groq_full_layer.py) · [Slice program](../compiler/groq_linear_vliw.py) · [RTL](../rtl/groq_vliw_layer.sv) · [VCS bench](../uvm_tb/vcs/full_layer_vliw/tb.sv) · [Independent PyTorch check](../uvm_tb/vcs/full_layer_vliw/check.py) · [Measurements](full_layer_measured.json)

Two text prompts each run through the checkpoint's embedding and all five decoder blocks.
A third run splits the first prompt across two launches. The last item returned is
the residual after block 4. The final model RMSNorm, language head, sampler and
autoregressive loop lie outside this test.

## Execution boundary

There are two programmable instruction memories. Only the first feeds the LPUs.

| Image | Reader | Work |
|---|---|---|
| `linear.hex` | `groq_matvec_cluster` with `P_PROGRAM=1` | 256 cycles × eight 144-bit slice words, shared by eight chips with relative NIM destination +1. MEM_W, MXM_W, VXM accumulator-byte extraction, NIM and MEM_E use the existing slice decoders. |
| `full.hex`, `prefix.hex`, `append.hex` | `groq_vliw_layer` | A project-specific command extension in the packed 144-bit format. Each command addresses a row, a row/head pair, a 32-column matrix tile or a range boundary. |
| `parameters.hex` | Controller configuration port | 25,437 words of 128 bits. Five weight/scale/table regions of 3,449 words followed by 8,192 embedding words. |
| `tokens.hex` | Token input at start | BOS plus 15 SentencePiece tokens. No precomputed hidden states, keys, scores or model outputs. |

The controller decodes target 5 and precision field 15 in its own memory. The
opcode is in `imm16`, the layer in `trace_tag`, and the row and head in the two
source fields. TILE carries a weight tile number, destination buffer, output
block and input chunk. Stage tags mark observation points. Sequencing follows
the program counter, which holds through each matrix operation. The DMA and
credit logic, signed shard reduction and controller arithmetic are RTL.
The host loads images and supplies output backpressure. It performs no matrix
reduction, attention or residual feedback during inference.

This is an eight-LPU functional design with extra controller storage and arithmetic.
The commands cannot run directly on the unextended ICU or on the single-chip
APB top. The simulator uses large arrays, wide combinational divisions and
integer square root. No synthesis, frequency, area or power result is implied.

## Shape and numerical contract

| Phase | Dimensions per token | Implementation |
|---|---|---|
| Pre-attention RMSNorm and QKV | 64 → 64 + 32 + 32 | Learned gamma. Four 32-column output tiles. |
| RoPE and KV | 8 Q heads, 4 KV heads, width 8 | Rotate all adjacent pairs of Q and K with absolute positions and base 10,000. Cache rotated K and unchanged V independently for every layer. |
| Causal grouped attention | 8 heads over positions 0 through r | Head h reads KV head floor(h/2). Separate SCORE, EXPONENT and MIX commands. |
| O projection and skip | 64 → 64 | Two tiles and the first residual add. |
| FFN RMSNorm, Gate, Up | 64 → 172 + 172 | Learned gamma. Eleven tiles, with eight unused output channels. The gate/up boundary lies inside one tile. |
| SwiGLU and Down | 172 → 64 | SiLU(gate) × up. Three K ranges with 64, 64 and 44 live lanes, two output tiles each. Sum raw partials before a single requantization. Add the second residual. |

Residuals and normalized activations use Q12. RMS divides by the integer square
root of floor(sum of squares / 64) + 168, including the Q24 epsilon. Weights
use per-output INT8 scaling and Q24 scales. Activations use dynamic per-row
INT8 scaling with peak at least one. Table construction rounds to nearest
even. Runtime signed division rounds ties away from zero.

For each row and head, form Q24 dot products with cached keys through the
current row. Subtract each score from the maximum over the visible prefix.
The bin index is the rounded gap times 11,585 divided by 2^34, implementing
the 1/√8 factor at 32 bins per unit. Exponentials use Q16 values of exp(−bin/32).
Bins ≥512 and all masked positions have zero weight. MIX divides the weighted
sum of V by the sum of exponentials, rounding once at the output. This
implements normalized, finite-precision Softmax. It avoids rounding each
probability separately. The sigmoid table for SwiGLU covers [−8,8] at step 1/32.

## What the tests observe

The testbench records 12 tensors per block, every head's masked raw scores,
exponential weights and denominator, plus 256 externally accepted output
words. It checks row order, instruction retirement and stability under stalls.
The CPU checker starts from the original SHA-256-checked checkpoint. It
tokenizes both prompts independently and computes the integer trajectory with
dense, unpadded PyTorch operations. It never reads packed weights or LUTs.
A separate FP32 trajectory uses complex rotary multiplication,
`torch.softmax` and `F.silu`. Its final normalized state is cross-checked against
the pre-existing [CPU prefill](../uvm_tb/vcs/stories_head/vectors.py).

| Seed | Input and check | Commands | Tiles | Eight-chip commits | Busy cycles |
|---|---|---:|---:|---:|---:|
| 9710 | Story A, 16 positions | 2,933 | 115 | 44,160 | 64,318 |
| 9711 | Same A, 15 positions then append one | 3,050 | 230 | 88,320 | 125,521 |
| 9712 | Story B, 16 positions | 2,933 | 115 | 44,160 | 64,318 |

Busy time counts controller execution and port stalls, excludes configuration,
and includes 64 blocked output cycles per test. Append still runs a full
16-row physical tile with inactive rows zeroed. The measured cost applies
to this fixed tile geometry.

All three runs matched 124,864 integer values each, including port readback.
The split run had **1,856 identical records** after aligning by block, stage,
row and head or output word. Prefix inputs were overwritten on append. No
K/V or earlier token was reloaded. In both prompts, all 64 context lanes at
position 15 differed from using the current V alone in every block. Down
changed 1,022 to 1,024 of the 1,024 residual lanes per block.

| Block | A cosine | A RMSE | A max abs | B cosine | B RMSE | B max abs |
|---|---:|---:|---:|---:|---:|---:|
| 0 | 0.999847 | 0.009673 | 0.056613 | 0.999827 | 0.010172 | 0.059158 |
| 1 | 0.999827 | 0.014157 | 0.066676 | 0.999815 | 0.014726 | 0.069870 |
| 2 | 0.999811 | 0.019658 | 0.097029 | 0.999786 | 0.019985 | 0.097029 |
| 3 | 0.999789 | 0.028947 | 0.117386 | 0.999736 | 0.029123 | 0.133998 |
| 4 | 0.999582 | 0.049387 | 0.224125 | 0.999491 | 0.053362 | 0.214557 |

The table compares all 16 × 64 dequantized residuals per block to FP32,
including error propagated from earlier blocks. Across both prompts, the
largest absolute probability difference from the FP32 teacher was 0.062457.
A separate local comparison applies double-precision Softmax to the same
fixed-point scores. Its largest absolute difference was 0.003992. These
two short inputs establish neither corpus accuracy nor long-context quality.

Fault checks cover a cold append (9713) and a missing exponential reduction
(9714). The checker also rejects seven one-bit edits to copies of the trace.
Those edits test the checker separately from injected RTL program faults.

## Run conditions and limits

Recorded on rgsver (node02), VCS X-2025.06-SP1 with UVM 1.2 and PyTorch
2.4.1 on CPU. The final layer suite ran two simulation workers pinned as a
group to CPUs 44–45. The compatibility suites ran serially on CPU 46.
Library thread counts were one. At launch the 64-CPU host reported 91%
idle and 43 GiB of available RAM. The cycle counts come from RTL handshakes
and include no wall-clock throughput estimate.

The compatibility run passed all six original `prog_cluster` cases. The
autonomous `stories_layer` passed 8900 and 8901, and its corrupted key and
byte-plane tests triggered their required failures. These remain independent
of the compiled controller results.

At the historical b13fb09 baseline, VCS reported ten TFIPC port-connection warnings in the cluster and matrix
service instances. Verilator 5.018 could not elaborate the defaulted module
inputs. The installed 5.037 development build elaborated this hierarchy but
exited on 64 warnings under `--lint-only -Wall`. They include ten MXM latch
diagnostics, two head-reducer combinational-loop diagnostics and shared
reset use across asynchronous and synchronous blocks. No width warning
remained in the new controller. The follow-up rerun below supersedes that lint status.

### Cluster lint and compatibility rerun

The existing controller hierarchy now passes Verilator 5.037 development
build `v5.036-117-gcfbcfd913` with zero warnings and errors using the command
below. No new waivers or command-line suppressions were added. The MXM
combinational temporaries have complete assignments, ArgMax has explicit
balanced tree levels, and cluster ports and widths are explicit. The
retirement FIFO writes on a valid committed reservation. Reset clears the
reservation and buffered counts asynchronously.

```bash
sed '/^uvm_tb/d' uvm_tb/vcs/full_layer_vliw/sources.f > "$RUN/dut.f"
verilator --lint-only -Wall -j 1 --top-module groq_vliw_layer -f "$RUN/dut.f"
```

On rgsver with VCS X-2025.06-SP1, two simulation workers on CPUs
44–45 passed 9700 and 9710–9712. Seeds 9701, 9713 and 9714 raised the
expected faults. All three positive layer traces and the entire PyTorch
comparison JSON matched b13fb09 byte for byte. There were no VCS compiler
warnings in either suite. This is the compatibility baseline for migration.

## Reproduce

Use Linux with VCS and its UVM 1.2 library, PyTorch on CPU, NumPy and
SentencePiece. Set `STORIES_MODEL` to the existing directory containing
`stories260K.bin` and `tok512.model`. Set `RUN` to an unused output path.

```bash
set -eu
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
python3 -B uvm_tb/vcs/full_layer_vliw/test_program.py
python3 -B uvm_tb/vcs/run.py --out "$RUN" --jobs 2 linear_vliw full_layer_vliw
python3 -B uvm_tb/vcs/full_layer_vliw/receipt.py "$RUN/full_layer_vliw" > "$RUN/receipt.json"
```

For compilation alone, run `python3 -B compiler/groq_full_layer.py "$IMAGES"`
with an empty output directory. The Python entry point is
`compiler.groq_model_compiler.compile_stories260k_layers(out_dir, model_dir, prompt)`.
The window test round-trips all 136 legal nonempty ranges. VCS exercises
[0,16), [0,15) and [15,16). The physical history capacity is 16 positions.

The original seed 9106 retains its historical file names and its 569-cycle
schedule. It uses cropped weights, synthetic KV, unnormalized exponential
weights and no FFN Down. The old GBIN size and compression ratio belong to
that fixture. The images above use separate, directly loaded memories.
