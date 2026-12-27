# Full VCS replay of 4ab2e8c

All **48 suites and 160 cases** in the frozen manifest set ran on the
same checkout. The runner reported **137 PASS, 23 EXPECTED_FAIL** and
zero unexpected outcomes. This count includes the E4M3 correction and
the native five-layer suites. No result was carried forward from the
44-suite snapshot. The separate zero-warning and exact historical FP32
checks below remain open.

* [Per-case evidence](../uvm_tb/vcs/snapshot_4ab2e8c.json) records the
  manifest revision and digests, ordered tests, seeds, expected tags,
  actual failure diagnostics and SHA-256 of each simulation log.
* [Run measurements](regression_4ab2e8c.json) include all 48 compile
  digests, warnings, detailed port diagnostics, fixed-point comparisons,
  decode results and the hash of the per-case file.
* The source was `4ab2e8c660627424202231090e330106511dfe7d`.
  A path comparison through `7523d34` found no changes to `rtl`,
  `sram_ip`, `uvm_tb`, `compiler` or `sw`. Later synthesis scripts and
  separate cluster assembly work do not gain VCS or gate coverage here.

## Execution and audit

VCS X-2025.06-SP1 Full64 with UVM 1.2 ran on HC-202609011030, WSL 2
Ubuntu 24.04, from 18:08 to 22:19 UTC on 2026-12-27. CPU 17 ran
`tail_long` followed by `stories_decode_stream`. CPU 16 ran the other
46 suites in sequence, interleaved with separate synthesis and timing
work. Each suite had one worker, single-thread math libraries, serial
builds, its own output tree and no GPU. Host times are unsuitable for
comparing accelerator throughput.

All 48 launcher statuses were zero. The audit reread `tests.tsv` from
Git, matched the exact simulator arguments including the DPI options
and injection flags, and reconciled each `results.tsv` row against
the case log. Positives require their pass tag and zero UVM errors and
fatals. Each negative requires the specified error set and one terminal
fatal with the expected tag. A generic fatal cannot substitute for a
scoreboard failure. The 20 tests covering the snapshot, network pair,
tail alignment, rolling guard and scheduled slots passed.

## Numerical checks beyond the verdicts

| Check | Fresh observations |
|---|---|
| Stories260K five blocks | Native and earlier VLIW each matched 374,592 integer values. The two traces for each seed 9710–9712 were byte-identical, 1,856 lines each. Their hashes also match the archived baseline. |
| Full network replay | Both runs retired 284 predictions in the same order, including 256 generated tokens. Each checked 145,408 logits. Network execution counted 14,286,336 transfers and 297,632 replays. |
| Feedback window | For 254 feedback tokens, resident execution took 826,580 simulated cycles and network execution 17,931,166. The measurement uses aligned feedback windows. |
| Scheduled and tail replay | 904 scheduled predictions matched rolling results with 2,842,176 transfers. All 456 short tail predictions agreed after slot-lifetime alignment even though 310 global retirement positions changed. |
| Long tail | 16 × 512 predictions, 7,952 feedback tokens, 45,252,608 intermediate checks, 25,755,648 transfers and 11,131,083 total cycles. |
| First-layer projections | Qwen2.5 0.5B, 1.5B, 3B and 7B plus Stories15M and 110M produced 26,880 readbacks and 143,360 partial dots across ten overlays. Host code performed INT64 accumulation and FP64 rescaling for 1,792 final outputs. These runs cover a projection subset. |

The [network comparison](DECODE_REPLAY.md#full-length-network-decode)
matched every recorded field in the earlier pair except the two log hashes.
This checks the integer trajectories. FP32 teacher top-1 agreement on
those prefixes was 124/142 and 126/142. No full-model Qwen throughput
or silicon frequency is inferred.

### 32K split attention

The main run used the existing default arithmetic. For the same fixture
the two-pass RTL result had cosine 0.5841968474 against FP64. An initial
supplementary audit of these logs used the wide-product reference by
mistake and rejected pass 0. The error is retained in
`logs/diagnosis.run`. Using the matching reference verified two packed
words in each pass. No main-run result was replaced.

A separate `--wide-product` replay passed 13 cases with 4,832 rescale
checks and raised the merged cosine to 0.7925977589. These cases are
outside the 160. Both modes replayed the actual pass-0 handoff and
detected independent maximum and output corruptions as `PROG_DATA`.
The estimated compute schedules are 34,898 and 34,094 cycles respectively.
Numerical error remains substantial even when the RTL matches the integer
model. These cycle counts come from the compiler.

## Open diagnostics

1. VCS issued 48 `LINX_KRNL` warnings on this WSL kernel. The stricter
   [native regression verifier](../uvm_tb/vcs/native_layer/verify_regression.py)
   stopped at `native_layer compile` with exit 1. Its zero-warning rule
   remains active.
2. There were 28 `TFIPC` warnings across 18 suites. A separate
   `+lint=TFIPC-L` rebuild of those 18 suites located 16 instantiation
   sites. Open inputs include local-write and tail control ports in
   `rtl/groq_causal_block.sv:101`, ping and tail inputs in
   `rtl/groq_decode_batch.sv:84`, and tile inputs in the Stories decode
   bench. Two diagnostic lists were truncated. The JSON identifies both
   sites. The review leaves port intent and possible X propagation open.
3. Running the [native receipt](../uvm_tb/vcs/native_layer/receipt.py)
   separately rejected the historical FP32 table at seed 9710. Comparing
   all three seeds found 345 floating-point statistics different from
   the stored table, maximum absolute difference 0.000003814697265625.
   All other discrete fields agreed. The two current implementations
   agreed on the recomputed statistics. Local PyTorch was 2.15.0+cu132
   on CPU, versus 2.4.1 on the original host. Causation is unresolved.
   Neither the reference data nor the equality rule was changed.

## Recheck the original archive

The recovery directory `full48_4ab2e8c` retains `frozen`, `runs`, `logs`,
`port_diag`, `checkB`, `wideReplay`, the two input manifests and the
launch scripts. Raw logs, model weights, simulation binaries and third-party
models stay outside Git. The archive uses absolute simulator paths.
From the repository root with `N` pointing to that original directory, run

```bash
set -euo pipefail
v=uvm_tb/vcs
s="$v/snapshot_4ab2e8c.json"
: "${N:?original full48_4ab2e8c archive}"
python3 -B "$v/audit_snapshot.py" "$N" "$s" | cmp - "$s"
python3 -B "$v/stories_decode_stream/audit_pair.py" \
  "$N/runs/stories_decode/stories_decode" \
  "$N/runs/stories_decode_stream/stories_decode_stream" |
  python3 -B -c 'import json, sys
assert json.load(sys.stdin) == json.load(open("docs/regression_4ab2e8c.json"))["network_pair"]'
python3 -B - "$N" "$s" <<'PY'
from collections import Counter
from hashlib import sha256
import json, re, sys
from pathlib import Path
root, snapshot = map(Path, sys.argv[1:])
record = json.loads(Path("docs/regression_4ab2e8c.json").read_text())
assert sha256(snapshot.read_bytes()).hexdigest() == record["snapshot_sha256"]
spec = json.loads(snapshot.read_text())
assert set(spec["runs"]) == set(record["compiles"])
warnings = Counter()
for name, folder in spec["runs"].items():
    entry = record["compiles"][name]
    data = (root / folder / name / "compile.log").read_bytes()
    assert sha256(data).hexdigest() == entry["sha256"], name
    tags = re.findall(r"^Warning-\[(\w+)\]", data.decode(), re.M)
    assert tags == entry["warnings"], name
    warnings.update(tags)
    if "TFIPC" in tags:
        detail = root / "port_diag" / name / "compile.log"
        assert sha256(detail.read_bytes()).hexdigest() == entry["port_detail_sha256"]
assert warnings == record["diagnostics"]["compiler_warning_counts"]
print(spec["suite_count"], spec["verdicts"], warnings)
PY
```

## Rebuild from frozen inputs

Use an isolated checkout at the source SHA, VCS on PATH, the SG13 SRAM
Verilog model directory in `VIEWS`, Stories260K checkpoint, tokenizer
and prompts in `STORIES_MODEL`, and the six-model JSON in
`GROQ_L0_INPUTS`. Set `GROQ_L0_SHA256` to the input hash recorded under
`layer0_projections`. Supply `FWHT_DIR` with the FWHT vectors and
`ONNX_PYTHON` with the ONNX environment interpreter. Use an empty
absolute `OUT`, a configured Python environment for the other suites,
and a single allocated CPU. This serial replay preserves all manifests.
Fresh logs contain paths and timestamps, so use the new audit output
for per-case comparison.

```bash
set -euo pipefail
: "${VIEWS:?}" "${STORIES_MODEL:?}" "${GROQ_L0_INPUTS:?}" "${GROQ_L0_SHA256:?}"
: "${ONNX_PYTHON:?}" "${FWHT_DIR:?}" "${OUT:?}" "${CPU:?}"
export VIEWS STORIES_MODEL GROQ_L0_INPUTS GROQ_L0_SHA256
export CUDA_VISIBLE_DEVICES="" MAKEFLAGS=-j1 OMP_NUM_THREADS=1 MKL_NUM_THREADS=1
export TORCH_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 NUMEXPR_NUM_THREADS=1
v=uvm_tb/vcs
test "$(git rev-parse HEAD)" = 4ab2e8c660627424202231090e330106511dfe7d
test ! -e "$OUT/runs"
mkdir -p "$OUT/runs"
for manifest in "$v"/*/tests.tsv; do
  suite=$(basename "$(dirname "$manifest")")
  py=python3
  extra=()
  path=${PYTHONPATH-}
  case "$suite" in
    onnx_vxm) py="$ONNX_PYTHON"; path="" ;;
    fwht_kv_commercial) extra=(--fwht-vectors "$FWHT_DIR") ;;
  esac
  PYTHONPATH="$path" taskset -c "$CPU" "$py" -B "$v/run.py" \
    --jobs 1 --out "$OUT/runs/$suite" "${extra[@]}" "$suite" >"$OUT/$suite.log" 2>&1
done
```

From a checkout containing the new snapshot, run
`python3 -B uvm_tb/vcs/audit_snapshot.py "$OUT" uvm_tb/vcs/snapshot_4ab2e8c.json`.
A replay must be evaluated on its own log contents and diagnostics.
