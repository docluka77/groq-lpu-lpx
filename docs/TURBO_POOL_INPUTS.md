# Stories260K prompt and feedback audit

The VCS tests drive `groq_decode_pool` with the supplied Stories260K
weights and tokenizer. They exercise the five-layer fixed-point datapath,
the pool scheduler and per-user state. The testbench checks 46 stage
outputs (5,524 values) and 512 logits for each retirement. This is a
subsystem test. It provides no full-chip VLIW, Qwen, perplexity or
silicon throughput result.

[The offline auditor](../uvm_tb/vcs/turbo_pool/audit_vectors.py)
checks the input token on every reference step. The first 15 positions
come from the pinned prompts, including BOS. Position 15 and later
must use the preceding prediction. The auditor unpacks signed 32-bit
logits with lane zero in the least significant word, then recomputes all
16 cumulative argmax decisions. A tie keeps the lowest vocabulary ID.
It verifies activation row widths and encoding. The SystemVerilog
checker remains responsible for comparing activation and logit values
against the independent fixed-point model.

For a completed simulation, the auditor replays predictions and
replacement events against each user's reference and quota. A swap
after retirement 1 + user mod 3 restarts at position zero of reference
(user + 7) mod users. Each admission must enter exactly one batch before retirement. The
auditor checks the standard launch command, the UVM summary, counters,
seed, flags and log location. It rejects simulator errors and duplicate
summary fields. It requires exact SHA-256 digests for the program image
and ordered reference files from the measured run. These digests bind
replays to this fixture. A new program image or reference generation
requires a separately reviewed fixture. Counts of feedback positions
and logit words follow from checked events and configuration. The
hardware feedback signal is checked in the testbench.

## Replayed evidence

The production design in this snapshot matches e814578. Tests used
VCS X-2025.06-SP1 on HC-202609011030, WSL Ubuntu 24.04, one simulation
at a time on CPU 17. Each row is a clean case. The cycle count is the
testbench summary, including its own initialization and stalls.

| Seed | Pool capacity | Active | Retired | Feedback inputs | Replacements | Cycles |
|---|---:|---:|---:|---:|---:|---:|
| 9201 | 16 | 1 | 32 | 17 | 0 | 198,585 |
| 9202 | 16 | 4 | 128 | 68 | 0 | 226,786 |
| 9203 | 16 | 16 | 512 | 272 | 0 | 396,168 |
| 9204 | 16 | 16 | 296 | 26 | 16 | 281,087 |
| 9261 | 64 | 32 | 640 | 160 | 0 | 409,137 |

All four `turbo_pool` cases passed. Seed 9261 is a partial
`turbo_pool64` result. Its 32 initial users have 31 distinct token
prefixes. The full manifest also requires 9262 and 9263. Its partial
result adds no suite to the [37-suite snapshot](DOT_PRESELECT.md).
The auditor also checked all 1,280 prepared 64-user reference steps
independently of simulation completion. The [JSON receipt](../uvm_tb/vcs/turbo_pool/input_audit.json)
records the image and vector hashes, case scope and simulation log
digests. The image and reference hashes were taken from retained
artifacts after generation. They are reproducibility checks and do
not establish authenticated provenance of earlier simulator inputs.

## Inputs and replay

Use the repository's validated `stories260K.bin` and `tok512.model`.
For 64 users, place the unmodified
[TinyStories validation file](https://huggingface.co/datasets/roneneldan/TinyStories/blob/5485261731eaac25dd8e5ebbc3839d0a9870b185/TinyStories-valid.txt)
in the same directory. The upstream dataset is by Ronen Eldan and
Yuanzhi Li. See the [dataset card](https://huggingface.co/datasets/roneneldan/TinyStories)
and [CDLA-Sharing-1.0](https://cdla.dev/sharing-1-0/).
The file is 19,447,282 bytes with SHA-256
`94e431816c4cce81ff71e4408ff8d3bda9a42e8d2663986697c3954288cb38b4`.
The run uses 16 built-in prompts and 48 excerpts. Its 64 different
texts become 55 distinct 15-token rows. The strict audit rejects
a missing or different validation file even though the existing
generator supports numbered fallback prompts. The prompt digest
preserves row order and duplicates. No weights or corpus excerpts
are included in the repository.

From a configured checkout, set STORIES_MODEL, VIEWS and a fresh
external OUT. Use a single allocated CPU with nested threads bounded.
The audit command takes the inner suite directory.

```bash
set -euo pipefail
: "${OUT:?new output root}" "${STORIES_MODEL:?assets}" "${VIEWS:?SG13 views}"
v=uvm_tb/vcs
python3 -B "$v/turbo_pool/test_audit_vectors.py" -v
for s in turbo_pool turbo_pool64; do
  python3 -B "$v/run.py" --jobs 1 --out "$OUT/$s" "$s"
  python3 -B "$v/turbo_pool/audit_vectors.py" "$OUT/$s/$s" "$STORIES_MODEL"
done
```

The default audit requires the full manifest. Use `--vectors-only`
for prepared files or `--seed 9261` for a single completed case.
Both modes label their scope in the JSON output. Run against the original
absolute build location with default simulation flags. The audit checks
this location against the command logged by run.py. Instrumented coverage
runs and additional simulator arguments are outside this fixture.
