# Barrier and rolling decode replay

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

## Coverage boundary and replay

The three suites ran from `e814578`. Their compiled source lists, test
tables and vector generator were unchanged through `2640e44`. The
new readers ran on the completed VCS logs under
`/home/ubuntu/groq_runs/recovery_e5565ee/dot01/more5`. The cumulative
pre-scale-fix snapshot now covers **41/44 suites, 123 passes and 18
expected failures**. Each suite and case counts once. This total
excludes tail_pool, tail_long and stories_decode_stream.
The [separate scale correction](DOT_E4M3.md) has its own focused results.
No latest-RTL full regression or end-to-end Qwen performance is claimed.

Use the [decode-pool setup](../uvm_tb/vcs/decode_pool/README.md)
and a fresh output directory.

```bash
set -euo pipefail
: "${OUT:?fresh output}" "${OR_CPUS:?one CPU}"
v=uvm_tb/vcs
taskset -c "$OR_CPUS" python3 -B "$v/decode_rolling/test_decode_guard.py" -v
taskset -c "$OR_CPUS" python3 -B "$v/scheduled_pool/test_slots.py" -v
taskset -c "$OR_CPUS" python3 -B "$v/run.py" --jobs 1 --out "$OUT" decode_steady decode_rolling scheduled_pool
```
