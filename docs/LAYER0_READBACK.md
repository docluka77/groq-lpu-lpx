# Real weight projection and decode evidence

The projection workload covers the first Q weight matrix of six models.
It runs an eight-chip `groq_programmable_cluster` with four input rows.
The accelerator returns the three low byte planes of each 16-term dot
product. The [independent reader](../uvm_tb/vcs/layer0_readback.py)
reconstructs the signed results from actual VCS readbacks. The host
reduces K, rescales each overlay separately and sums the real-valued
partial matrices. The reference is the unquantized embedding slice
multiplied by the transpose of the Q weights in FP64.

| Checkpoint | Tested rows × K | Embedding rows | Overlays | Cycles | Cosine | SQNR (dB) |
|---|---:|---:|---:|---:|---:|---:|
| Stories15M | 128 × 288 | 0–3 | 1 | 523 | 0.999866 | 35.61 |
| Stories110M | 64 × 768 | 0–3 | 1 | 623 | 0.999841 | 34.81 |
| Qwen2.5-0.5B | 64 × 896 | 100–103 | 1 | 723 | 0.999976 | 43.06 |
| Qwen2.5-1.5B | 64 × 1,024 of 1,536 | 100–103 | 1 | 823 | 0.999953 | 40.20 |
| Qwen2.5-3B | 64 × 2,048 | 200–203 | 2 | 1,646 | 0.999924 | 38.15 |
| Qwen2.5-7B | 64 × 3,584 | 200–203 | 4 | 2,892 | 0.999991 | 47.11 |

Cycle counts sum execution across overlays. The 7B split has three
1,024-wide programs and one 512-wide program. Their execution lengths
are 823, 823, 823 and 423 cycles. Loads, host work and model serving
are outside these counts. The input is a raw embedding, without the
preceding RMSNorm or the Q bias. Only the selected output rows are
tested. The 1.5B case also slices K. This workload cannot establish
end-to-end generation, token accuracy, perplexity, TTFT or energy per
token for Qwen.

## What the simulations check

The reader expands NIM and VXM timing directly from 144-bit IMEM words.
It verifies the route, program end, three accumulator planes in each
hemisphere, seed, log order and UVM counters. Each destination maps to
its predecessor on the eight-chip ring. Groups of four source chips
supply disjoint 16-lane K chunks, with zero padding at K = 288.
The signed 24-bit result is sufficient for one cleared 16-term dot
because 16 × 127² = 258,064. The high eight accumulator bits are
unobserved. This argument does not extend to an arbitrary accumulated
INT32 value.

The default and registered INT8 product configurations returned identical
program cycles, checkpoint times, destinations and words. The
[configuration comparison](../uvm_tb/vcs/compare_cluster_runs.py) checks
the compile commands and verifies all three program input files per case.
Per configuration the tests checked 26,880 words and 143,360 signed
partial dots against independent integer products. All 2,816 host
reductions across the ten overlays matched an INT64 reference. They
formed 1,792 final projection values. The table uses reconstructed RTL
results. The generator's own pre-simulation estimates remain separate.
Negative tests cover altered IMEM, chip, timing, lane and plane data,
including equal alterations to the expected and actual streams.

### Inputs

The [optional exporter](../uvm_tb/vcs/layer0_inputs.py) reads the
required FP32 rows from Stories and the original BF16 bytes from
single or indexed Qwen checkpoints. It validates tensor boundaries
and stores only the test rows in a private archive. Regular model
directories still work without either override. Set both the archive
path and its expected SHA-256 to use slices. The SHA-256 checks
integrity relative to the supplied digest. It does not authenticate
the original model provider.

The input on `node02` came from the existing rgsver project
`/home/heyiran/docluka77-chip-verification/runs/groq_eng_20261218/models`.
Two read-only CPU exports returned identical 1,851,496-byte JSON files
with SHA-256 `96d9c4dd565b62d229f82582eb5abb9a0eac8869793e0557ecfc5cf4b771c036`.
No GPU or remote build was used. All 42 regenerated artifact hashes
matched the archived `vcs_largemodel_r1/llm_largemodel_vcs` and
`commercial_32k_v1/vcs_3b7b_overlays` files. These are the IMEM, SRAM,
readback and compile reports for ten programs plus two suite summaries.
Raw weights and generated vectors remain outside Git.

## Additional Stories260K tests

These tests use separate Stories260K paths with their own scoreboards.
Their results cannot be extrapolated to the Qwen projections.

| Test | Observations |
|---|---|
| Direct decode 8910 | 284 retired, 1,420 KV checks, 145,408 logits, 931,472 cycles |
| Injected 8911 | Expected DECODE_BITS failure |
| Network 8912 | 4 retired, 2,048 logits, 201,216 transfers, 4,192 replays |
| Turbo replay 9252 | 232 retired requests, 16 replacements, 22,008 replays |
| Turbo pool 9203 | 512 of 512 retired over 32 batches, 396,168 cycles |
| Low-latency pool 9403 | 256 of 256 retired over 16 batches, 190,795 cycles |

For 9203 the checker reports a median grant-to-retirement interval of
11,485 cycles and p99 of 11,546. The aligned decode window has 272
token gaps over 195,599 cycles. These are simulator counts for that
fixture. Test 9403 has a different length and provides no matched
speedup comparison.

## Manifest coverage

The manifest count comes from the 43 directories with `tests.tsv`
under `uvm_tb/vcs`. The chip RTL stayed at `426ed1b` across these runs.
Launcher, compiler and testbench repairs landed in stages. Each
manifest case counts once, including when both MXM builds ran it.

| WSL evidence | Suites | Passed | Expected failure |
|---|---:|---:|---:|
| `hix01/full22` | 22 | 69 | 12 |
| `hix01/stories2` | 2 | 3 | 4 |
| `hix01/decode1` | 5 | 12 | 1 |
| `qproj01/run2/projections` | 2 | 10 | 0 |
| Total | 31 | 94 | 17 |

There were no unexpected failures in these records. The twelve suites
outside the aggregate remain open. The next decode checks are
`stories_decode_stream`, `decode_batch`, `decode_pool`,
`decode_residency`, `decode_rolling` and `decode_steady`. Pool and tail
checks still include `base_pool`, `scheduled_pool`, `turbo_pool64`,
`tail_long` and `tail_pool`. The separate ONNX check is `onnx_vxm`.
See [regression repairs](REGRESSION_REPAIRS.md) for the earlier
failures and the corrected reference models.

## Reproduction

Use [the WSL setup](WSL_RECOVERY.md) and a free logical CPU.
Set `model_root` to the existing models directory, `private` to
a fresh absolute directory outside the checkout, and `run` to
a separate fresh absolute directory. The exporter can run on the
model host. Transfer only the private archive and check its digest
at the receiver. Keep the archive and model-derived artifacts private.

```bash
set -euo pipefail
umask 077
mkdir "$private" "$run"
v=uvm_tb/vcs
taskset -c "$OR_CPUS" python3 -B "$v/layer0_inputs.py" "$model_root" >"$private/model.json"
export GROQ_L0_INPUTS="$private/model.json"
GROQ_L0_SHA256=$(sha256sum "$GROQ_L0_INPUTS" | cut -d' ' -f1)
export GROQ_L0_SHA256
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
python3 -B "$v/test_layer0_inputs.py" -v
python3 -B -m unittest -v uvm_tb.vcs.test_layer0_readback
for mode in default int8; do
  opts=()
  if [[ $mode == int8 ]]; then opts=(--mxm-int8-only); fi
  d="$run/$mode"
  taskset -c "$OR_CPUS" python3 -B "$v/run.py" --jobs 1 "${opts[@]}" --out "$d" \
    llm_largemodel_vcs llm_largemodel_3b7b
  taskset -c "$OR_CPUS" python3 -B "$v/layer0_readback.py" "$GROQ_L0_INPUTS" "$GROQ_L0_SHA256" \
    "$d/llm_largemodel_vcs" "$d/llm_largemodel_3b7b" >"$run/$mode.json"
done
python3 -B "$v/compare_cluster_runs.py" projection "$run/default" "$run/int8" >"$run/pair.json"
```

Evidence on `HC-202609011030` is under
`/home/ubuntu/groq_runs/recovery_e5565ee`. The projection records
are in `qproj01/run2` and `qproj01/int8`, the Stories decode logs in `hix01/decode1`.
VCS X-2025.06-SP1 used one worker per launch and one logical CPU
per worker. The SG13 functional models for the pool tests were
verified by SHA-256. No GPU was allocated.
