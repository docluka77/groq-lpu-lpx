# Barrier and rolling decode replay

The [48-suite replay](REGRESSION_4AB2E8C.md) repeated these checks at
`4ab2e8c`. It reproduced the 904 scheduled predictions, 456 aligned tail
predictions, the 8,192-prediction long case and all 284 ordered resident
and network predictions. The [new measurements](regression_4ab2e8c.json)
keep the two new log hashes separate from the earlier measurements below.

Both VCS suites reproduced the fixed-width results with the same
28,525-word Stories260K image, five layer files and 16 reference
trajectories. All 22 file digests matched. The six logs and the
inputs have separate [digests and measurements](../uvm_tb/vcs/decode_rolling/replayed.json).
Simulation used VCS X-2025.06-SP1 on HC-202609011030, WSL Ubuntu 24.04,
one worker bound to CPU 17. The runs shared the host with the CPU 16
chip flow. Results below use simulated cycles. They describe the
eight-chip decode subsystem with its own integer reference, without
an assumed clock frequency.

| Schedule | Seed | Retired | Feedback | Batches | Cycles including load | Intermediate checks |
|---|---:|---:|---:|---:|---:|---:|
| Barrier | 8940 | 32 | 17 | 32 | 356,222 | 176,768 |
| Barrier | 8941 | 512 | 272 | 32 | 1,176,244 | 2,828,288 |
| Barrier | 8942 | 328 | 88 | 33 | 871,071 | 1,811,872 |
| Rolling | 8951 | 64 | 0 | 4 | 114,713 | 353,536 |
| Rolling | 8941 | 512 | 272 | 32 | 722,043 | 2,828,288 |
| Rolling | 8952 | 328 | 57 | 39 | 591,166 | 1,811,872 |

The paired 16-user comparison uses seed 8941 only. It measures the
combined rolling, early-issue and dense II=2 schedule against the
barrier configuration. The first 15 positions of each trajectory
use prompt inputs. Position 14 produces the first prediction. Each
of the subsequent 17 positions consumes the prior prediction.

| Seed 8941 | Barrier | Rolling with early issue and II=2 |
|---|---:|---:|
| First feedback grant through last retirement, inclusive | 610,982 | 369,716 |
| Last prompt retirement to last feedback retirement | 610,982 | 369,701 |
| Feedback tokens per million cycles, retirement window | 445.185 | 735.730 |
| Per-user token gap P50 / P99, cycles | 35,951 / 36,036 | 21,752 / 21,848 |

The 15-cycle offset is visible in the rolling log. The retirement
window excludes the prompt boundary itself. The log readers keep both
windows and require all counted feedback to retire after that boundary.
The variable cases use different replacement and pause histories, so
their two cycle counts do not isolate the scheduler's effect.

## What counts as an early admission

The bench counts grants while busy, including the cycle when queued
peers launch. The original `queued_before_drain` field preserves that
count for compatibility. Two disjoint counters now explain it.

| Rolling seed | Grants while busy | Previous batch still live | Joined at launch | Replacements |
|---|---:|---:|---:|---:|
| 8951 | 48 | 45 | 3 | 16 |
| 8941 | 496 | 465 | 31 | 0 |
| 8952 | 327 | 311 | 16 | 16 |

The readers validate lane quotas, single-user batches, event ordering,
launch times, grant eligibility, retirement ownership and same-cycle
replacement. Rolling grants are due on the first eligible cycle. The
random pause is only observable as an inclusive 40,000–62,000 cycle
range. Barrier cases may also wait for peers or a matrix reload. The
new checks preserve all previously reported fields on the six logs.
Seven in-memory test groups cover valid traces and malformed events.
A one-cycle delay introduced into an in-memory copy of the 8951 log
was rejected. Raw VCS logs remain unchanged.

## Dispatch and retirement on the same workloads

The [hardware monitor](../uvm_tb/vcs/scheduled_pool/slots.sv) follows
actual issue events for 27 slots. It checks the multiply, quantization,
ring destination, release, addresses, readback, payload and owner against
its own cycle offsets. It does not consume the compiler's schedule table.
Each chip must retire every dispatch before the simulation ends.

| Scheduled seed | Retired requests | Transfers per chip | Intermediate checks | Cycles including load |
|---|---:|---:|---:|---:|
| 8951 | 64 | 25,152 | 353,536 | 114,713 |
| 8941 | 512 | 201,216 | 2,828,288 | 722,043 |
| 8952 | 328 | 128,904 | 1,811,872 | 591,166 |

Across the three [recorded runs](../uvm_tb/vcs/scheduled_pool/replayed.json),
all 2,842,176 transfers retired on eight chips. Each chip ended with
an empty slot mask and zero page restarts. This configuration disables
the tail preload. All 22 input digests, the 904 ordered prediction
triples (user, position, token), admission counts and cycle metrics
match the rolling runs without this monitor. This adds observability
on the same three workloads. It adds no new token trajectories.

The scheduled and tail readers share a check for all eight lifetime
records and all eight preload records. It rejects ambiguous log selection,
nonintegral per-chip counts, leaked slots, duplicate records, missing
predictions and unfinished preloads. Three in-memory test groups exercise
the shared checker with and without tail preload.

## Tail preload and slot reuse

The [four short runs](../uvm_tb/vcs/tail_pool/replayed.json) used the same
22 input files as both controls. Each log passed the single-user or rolling
reference checker and all eight lifetime and preload checks before comparison.
Together these runs retired 456 requests, checked 2,518,944 intermediate
values and accounted for 1,433,664 transfers. No reservation or preload
remained at drain.

| Tail seed | Control suite / seed | Retired | Control cycles | Tail cycles | Restarts per chip | Changed positions in global order |
|---|---|---:|---:|---:|---:|---:|
| 8960 | base_pool / 8960 | 32 | 266,734 | 215,073 | 4,160 | 0 |
| 8961 | base_pool / 8960 | 32 | 266,734 | 214,946 | 4,160 | 0 |
| 8951 | scheduled_pool / 8951 | 64 | 114,713 | 105,115 | 520 | 0 |
| 8952 | scheduled_pool / 8952 | 328 | 591,166 | 519,461 | 5,460 | 310 |

The paired clean seed 8960 delivered 17 feedback tokens in 100,332
cycles after the prompt boundary, down from 127,798. Throughput rose
27.375% from 133.022 to 169.437 feedback tokens per million simulated
cycles. Seed 8961 exercises replay with a different seed and shares
only the functional control. Seed 8952 split into 42 batches versus
39 in the control, so the cycle difference includes changed scheduling.

On replacement, the incoming user starts again at position zero.
The [comparator](../uvm_tb/vcs/tail_pool/compare.py) checks the order
within each lifetime and aligns on slot, generation, reference, position
and token. All 328 predictions in 8952 match after alignment despite
310 changed positions in global order. A negative test exchanges two
generations' position-zero tokens while preserving every original
(slot, position, token) triple. The comparison rejects that exchange.

The separate [long replay](../uvm_tb/vcs/tail_long/replayed.json) of
seed 8943 used 16 users × 512 positions. Its longer reference files,
ordered token digest, counts and latency metrics agree with the
[candidate in the archived pair](../uvm_tb/vcs/tail_long/results.json).
The run took 11,131,083 cycles with 45,252,608 intermediate checks,
25,755,648 transfers and 66,560 preload restarts per chip. The 7,952
feedback tokens span 10,814,371 cycles at 735.318 per million cycles.
Of the 8,176 grants while busy, 7,665 overlapped a live batch and 511
joined at launch. The archived dense control was not rerun here.

## Full-length network decode

Seed 8910 completed on both [Stories260K paths](../uvm_tb/vcs/stories_decode/README.md).
The network configuration exercises eight LPUs with a single active matrix
row. Two users issue 142 inputs each. The first generated token comes at
position 14. Each user then consumes 127 feedback tokens. The bench
poisons the host token bus during feedback. User 1 pauses after 23
retirements until user 0 has retired 28 requests.

| RTL counter or interval | Resident | Network |
|---|---:|---:|
| Accepted / retired | 284 / 284 | 284 / 284 |
| New KV entries checked | 1,420 | 1,420 |
| Intermediate values checked | 1,568,816 | 1,568,816 |
| Logits checked | 145,408 | 145,408 |
| Transfers / replays | 0 / 0 | 14,286,336 / 297,632 |
| First generated token cycle, users 0 / 1 | 102,247 / 104,852 | 2,055,082 / 2,125,050 |
| End cycle including drain | 931,472 | 20,056,256 |
| Shared feedback window (cycles) | 826,580 | 17,931,166 |
| Feedback tokens per million simulated cycles | 307.290 | 14.165 |

The [paired log audit](../uvm_tb/vcs/stories_decode_stream/audit_pair.py)
matched ten input hashes and reconstructed signed running argmax values
from each 32-logit block of the fixed-point vectors. All 284 ordered
predictions agree, including the prompt positions and both 128-token
continuations. The [receipt](../uvm_tb/vcs/stories_decode_stream/replayed.json)
includes the per-user boundaries. The common window starts just after
both prompt boundaries and ends at the last retirement. It contains 254
feedback tokens in each run. The FP32 teacher agreed on 124/128 and
126/128 generated predictions on the integer-generated prefixes. These
teacher measurements are distinct from RTL agreement with fixed point.

The network replay ran for 1 h 09 min 26 s on CPU 17 with GPU visibility
disabled, VCS X-2025.06-SP1 and UVM 1.2. VCS warned about the WSL kernel.
The original `dot01/more6/stories_decode_stream` attempt received SIGHUP
after 31 predictions. Its predictions and cycles match the beginning of
the completed run in `dot01/more7/stories_decode_stream`. Only the latter
contributes a result. The resident control is from `memaddr01/decode5`.
Elapsed host time has no role in the simulated-cycle comparison.

## Coverage boundary and replay

The rolling, tail and full network simulations used `e814578`. The tail records are
under `dot01/more5` and `dot01/more6` in the WSL recovery archive.
The cumulative pre-scale-correction snapshot covers **44/44 suites,
129 passes and 18 expected failures**. The manifest at `b7ebf96`
includes chip case 9507 added after `e814578`. Both commits have
identical RTL and SRAM trees. This is a multi-run archive across test
revisions. The [case index](../uvm_tb/vcs/snapshot_b7ebf96.json) counts
each manifest row once. The [reader](../uvm_tb/vcs/audit_snapshot.py)
reconciles all 147 case commands, paths, verdicts, UVM event tags and
summary counts. Negative cases require the complete expected error
families and fatal summary, including simultaneous LPX and VXM/NIM
injections. Simulations with the same seed remain distinct by case
index and arguments. The original runner tables supply the process
verdicts. Re-reading the logs cannot independently recover historical
exit codes or prove the source identity of each compiled binary.

At `2e5cbd8` the branch has 48 suites and 160 cases. The extra
linear_vliw, full_layer_vliw, native_layer and q12_pipeline manifests
are outside this 44-suite set.
The [separate scale correction](DOT_E4M3.md) has its own focused results.
This cumulative set does not certify the newer RTL or measure Qwen inference.

Use the [decode-pool setup](../uvm_tb/vcs/decode_pool/README.md)
and a fresh output directory.

```bash
set -euo pipefail
: "${OUT:?fresh output}" "${OR_CPUS:?one CPU}"
v=uvm_tb/vcs
taskset -c "$OR_CPUS" python3 -B "$v/decode_rolling/test_decode_guard.py" -v
taskset -c "$OR_CPUS" python3 -B "$v/scheduled_pool/test_slots.py" -v
taskset -c "$OR_CPUS" python3 -B "$v/tail_pool/test_compare.py" -v
taskset -c "$OR_CPUS" python3 -B "$v/run.py" --jobs 1 --out "$OUT" \
    decode_steady decode_rolling scheduled_pool base_pool tail_pool tail_long
taskset -c "$OR_CPUS" python3 -B "$v/tail_pool/compare.py" \
    "$OUT/base_pool" "$OUT/scheduled_pool" "$OUT/tail_pool"
```


Use the original archive root for the snapshot audit because the runner
recorded absolute build and log paths. The independent checks write to
stdout. The committed JSON files contain the expected results.

```bash
set -euo pipefail
: "${ARCHIVE:?WSL recovery_e5565ee directory}" "${OR_CPUS:?one CPU}"
v=uvm_tb/vcs
taskset -c "$OR_CPUS" python3 -B "$v/test_audit_snapshot.py" -v
taskset -c "$OR_CPUS" python3 -B "$v/stories_decode_stream/test_pair.py" -v
taskset -c "$OR_CPUS" python3 -B "$v/audit_snapshot.py" "$ARCHIVE" "$v/snapshot_b7ebf96.json" | cmp - "$v/snapshot_b7ebf96.json"
taskset -c "$OR_CPUS" python3 -B "$v/stories_decode_stream/audit_pair.py" \
    "$ARCHIVE/memaddr01/decode5/stories_decode/stories_decode" \
    "$ARCHIVE/dot01/more7/stories_decode_stream/stories_decode_stream" | cmp - "$v/stories_decode_stream/replayed.json"
```
