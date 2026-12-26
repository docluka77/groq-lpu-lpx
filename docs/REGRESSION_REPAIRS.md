# Regression repairs and actual RTL state replay

Subsequent experiments retain this schedule by default. See the
[wide rescale option](SPLIT_KV_WIDE.md) for the paired RTL accuracy
test and [projection replay](LAYER0_READBACK.md) for further coverage.

The expanded VCS run recorded in [NIM preselection](NIM_PRESELECT.md)
exposed two separate defects. The first affected the reference model
for an existing six-block test. The second emitted real out-of-bounds
memory reads. This change preserves the chip RTL at `426ed1b`.

## Split-KV tail reads

For every 128 context tokens, each of the eight chips holds
one tile. Each tile occupies 16 rows per memory side.
The first 64 tiles per chip use bank 3. The next 64 use bank 0. A loop
segment must stop at the earliest of the populated extent, the end of
the current bank and the 15-tile AGU limit. The old first-bank rule
continued to the next segment boundary even when fewer tiles were
loaded. The resulting reads returned X from uninitialized memory.

| Seed | K layout | Context | Old schedule, failed | Corrected schedule, passed |
|---|---|---:|---:|---:|
| 9802 | live SXM transpose | 512 | 2,768 cycles | 956 cycles |
| 9805 | pre-tiled | 512 | 2,480 | 884 |
| 9806 | pre-tiled | 1,024 | 2,480 | 1,416 |
| 9808 | pre-tiled | 4,096 | 6,474 | 4,612 |

The failed cycle counts cannot establish a speedup. For example,
a 512-token input populates rows 0–63. The first loop used to issue
240 reads from row 16 through row 255. The corrected loop reads 48
rows from 16 through 63. All 13 original VCS configurations retained
identical SRAM preload files and expected numerical outputs. The nine
previously passing cases retained identical IMEM and readback files.
The corrected VCS results are 9/9 for the short suite and 4/4 for the
longest cases, with no test-vector or memory-initialization workaround.

The independent [instruction replay](../compiler/test_longctx_bounds.py)
decodes packed 144-bit instructions and walks both ICU loop slots and
the linear AGU. It infers expected addresses and preload contents from
the tensors, independently of the compiler's own expanded schedule.
It checked all 128 legal single-pass lengths in both layouts, 256
configurations and 4,096 MEM programs. Six mutations test illegal
row 64, a repeated valid address and early termination on both layouts.
These checks concern traversal, timing and data placement.

## Using observed state in the 32K merge

The generated 32,768-token fixture splits into two 16,384-token
programs. The original second program starts from compiler-predicted
max and output vectors. An extra [host relay](../uvm_tb/vcs/llm_ultralong_32k/replay_handoff.py)
now reads two actual 128-bit RTL checkpoints from the first simulation
and replaces both carry rows in a fresh SRAM image for the second one.
The original IMEM and expected results stay untouched.

| Stage | Maximum | Output | Schedule |
|---|---|---|---:|
| Pass 0 | cycle 17,369, chip 1 | cycle 17,375, chip 2 | 17,394 cycles |
| Pass 1 | cycle 17,479, chip 1 | cycle 17,485, chip 2 | 17,504 cycles |

The host stages the observed words in chip 0 west bank 2 rows 18 and 19.
Both pass-one readbacks matched. Replacing just the carried maximum
with sixteen 0x7f bytes caused the intended `PROG_DATA` failure at
cycle 17,479, with 0x7f instead of 0x35 in each lane. The 34,898 cycles
exclude both program loads, host transfer, simulation setup and negative
testing. Two separate simulations are involved. No continuous on-device
handoff or physical 332 MHz measurement is implied.

The deterministic inputs are generated tensors with a planted token.
The fixture's compiler-side cosine against normalized FP64 attention
is **0.584197**. Its RTL output matches the integer reference exactly.
This gap limits any claim about numerical fidelity to normalized
attention or model quality.

## Six-block lockstep

Both the parent and the NIM branch reproduced 39,458 DOT mismatches
and 37,500 KV quantization mismatches in 50,000 cycles at seed 3291.
The stale DPI model discarded upper bits of the NVFP4 scale product,
misaligned FP8 exponents and used earlier KV scale and rounding rules.
For example, the all-ones NVFP4 case has a raw sum of 4,608 and a
scale product of 225. After a six-bit shift and scaling, the unaccumulated
result is 0x001fa400. The previous model gave 0x00002400.
For an all-zero input, the default shared scales are 113 for MXFP8
and 124 for NVFP4. The old implementation expected 120 and 125.

The repaired C++ model decodes FP8 significands and exponents, handles
signed scaling, retains the full NVFP4 scale product, and rounds the
KV magnitude codes before saturation. The UVM monitor rejects X/Z at
the DOT and KV interfaces before conversion into two-state fields.
MXINT8 and automatic promotion are explicitly disabled for this test.
The original 50,000-cycle stimulus and field comparisons remain in place.
The clean run passed 300,000 module comparisons. The injected run
caused exactly 50,000 SXM mismatches, zero in the other five blocks.
A new post-check rejects unrelated failures in an expected-failure run.
Twelve summary mutations were rejected. This is a bit-level check of
the project formats, without a vendor arithmetic compatibility claim.

## Real model sampler trace

The recovered Qwen2.5 0.5B draft and 7B target fixture has four prompts
of 16 steps each. The current VCS run checks path eligibility, best leaf,
depth including the root, emission count, KV advance and all 40 committed
bits on every step. A separate Python checker validates the six columns
against the input probabilities, topology, random draws and metadata.
All 384 fields matched. The 64 rows produced 231 new tokens by the
fixture's accounting, or 3.609375 per step. The captured text also
matches the archived output byte for byte.

The testbench rejected empty, short, extra, mistagged and unknown-valued
input traces. The Python checker passed 12 tests including independent
mutations of all six columns, rejected ancestors and threshold ties.
Model inference, probability extraction and bonus selection were performed
in software when the trace was generated. Only the low eight bits of
each token ID enter the sampler. Full-vocabulary IDs, live Qwen logits
and end-to-end generation were outside this run.

## Evidence and replay

The WSL Ubuntu 24.04 archive on `HC-202609011030` is
`/home/ubuntu/groq_runs/recovery_e5565ee/hix01`. CPU 16 ran one
VCS X-2025.06-SP1 job at a time. CPU 17 was reserved for the separate
ASAP7 analysis. The model trace and metadata came from
`commercial_32k_v1/vcs_spec_05b_7b` in the original rgsver project.
All three files were SHA-256 verified on transfer. They remain outside
Git in `spec_in`. The sampler replay is separate from manifest counts.

- `before1` and `candidate1` retain the lockstep reproduction and repair.
- `long1`, `bounds1`, `handoff1` and `guards2` contain the numerical,
  traversal, relay and negative-control runs. `spec1` holds the sampler.
- `full22` contains a fresh 22-suite run, 69 passes, 12 expected failures
  and zero unexpected failures. The receipt checks every manifest row
  in order, duplicate seeds, expected error tags, and launcher exit codes
  including post-processing. The selected suites are listed in
  [ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json).
- `stories2` adds the Stories260K output head and layer tests,
  three passes and four expected failures. Together these cover
  24 of 43 suites, 72 passes and 16 expected failures. Some additional
  tests use separate launchers. No historical 44-suite total was carried forward.

Configure [the Linux tools and Stories260K inputs](WSL_RECOVERY.md).
Choose a free CPU in `OR_CPUS`, a fresh absolute directory in `run`
and the external vectors in `inputs`.

```bash
mkdir "$run"
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
taskset -c "$OR_CPUS" python3 -B compiler/test_longctx_bounds.py --all
taskset -c "$OR_CPUS" python3 -B uvm_tb/vcs/run.py --jobs 1 --out "$run/vcs" \
  high_intensity_cross_ref llm_longctx_bench llm_ultralong_32k
f=uvm_tb/vcs/llm_ultralong_32k
python3 -B "$f/test_handoff.py"
taskset -c "$OR_CPUS" python3 -B "$f/replay_handoff.py" "$run/vcs/llm_ultralong_32k" "$run/relay"
s=uvm_tb/vcs/spec_05b_7b_rtl
python3 -B "$s/test_replay.py"
bash "$s/run_replay.sh" "$inputs/spec_05b_7b_vcs_vec.txt" "$inputs/spec_05b_7b_meta.json" "$run/spec"
```
