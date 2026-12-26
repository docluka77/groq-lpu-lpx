# Resident eight-chip decode under a continuous workload

[WSL replay and log validation](../../../docs/DECODE_REPLAY.md) covers both schedules, the two measurement windows and grant timing.

Run from the repository root with VCS/UVM, STORIES_MODEL and the SG13
VIEWS described in ../decode_pool/README.md. Provide a new output path.

```sh
python3 -B uvm_tb/vcs/run.py decode_steady decode_pool --jobs 1 --out results
bash formal/weight_map/run.sh proof_map
bash formal/batch_reduce/run.sh proof_reduce
```

Each VCS case loads a single image of 28,525 words and keeps the same
16-lane RTL elaboration. Context positions 0 through 14 use the user's
prompt, then the decoder uses internal token feedback. The host drives
511 during feedback. At each stage the scoreboard compares the actual
token and position against an independent integer trajectory. The
testbench checks all 46 stages, 512 logits per position, transfer and
return timing, inactive-page prefetches, backpressure stability, context
ownership and retirement. The admission mask can change only between
batches. A slow lane can still delay the next grant.

Seed 8942 staggers the first offers, pauses individual users for
40,000 to 62,000 cycles, varies quotas from 17 to 24 and injects CRC
errors. There is no context replacement after the quota is reached.
This measures the closed-loop service on finite requests. The other two
cases use fixed widths, no injected CRC faults and different random
backpressure seeds.

| Seed | Users | Retired | Batches | All cycles | Requests/Mcycle including load | Resident requests/Mcycle |
|---|---:|---:|---:|---:|---:|---:|
| 8940 | 1 | 32 | 32 | 356,222 | 89.83 | 97.66 |
| 8941 | 16 | 512 | 32 | 1,176,244 | 435.28 | 446.12 |
| 8942 | 16 variable | 328 | 33 | 871,071 | 376.55 | 389.31 |

Resident time is inclusive from first grant to last retirement.
Measure feedback separately from the first grant at position 15
through retirement of position 31. Exclude the position 14 output,
which is the first prediction from the prompt.

| Fixed width | Feedback tokens | Feedback cycles | Tokens/Mcycle | Per-user gap p50 / p99 in cycles |
|---|---:|---:|---:|---:|
| 1 | 17 | 175,397 | 96.92 | 10,329 / 10,413 |
| 16 | 272 | 610,982 | 445.18 | 35,951 / 36,036 |

The aggregate rate rose 4.59 times while per-user latency increased.
Percentiles use nearest rank and the single-user p99 is its sample
maximum. No clock frequency or silicon throughput is assumed.
There is no paired reload-every-token run, so the difference does
not isolate the contribution of any one RTL feature.

Across the three runs there were 872 grants and retirements, 4,816,928
intermediate checks, 446,464 logits, 201,760 overlapping weight beats
and 34,584 replays. The variable case used 27 masks. Its p99 grant to
retirement was 34,314 cycles, excluding time waiting to be granted.
See steady.json for all statistics. check.py reconstructs ownership
independently of the testbench summary. Omission, duplication, wrong
prediction and wrong mask mutations were rejected by both check.py and
progress.py on the full-width trace.

## Longer trajectories

Use the same compiled binary, a new case directory and longer integer
vectors. The following example uses 512 positions per lane. The progress
reader is for uniform widths only. It checks the available prediction
prefix and reports complete batch boundaries. It never certifies PASS.

```sh
V="$PWD/uvm_tb/vcs"
B="$PWD/results/decode_steady"
R="$PWD/long"
mkdir "$R"
python3 -B "$V/stories_decode/vectors.py" "$R" --pool --steps 512
cmp "$B/image.hex" "$R/image.hex"
D="$R/01_batch_test_8943"
mkdir "$D"
(cd "$D" && "$B/simv" +UVM_TESTNAME=batch_test +ntb_random_seed=8943 +UVM_VERBOSITY=UVM_LOW +DIR="$R" +USERS=16 +STEPS=512 +CLEAN >sim.log 2>&1)
python3 -B "$V/decode_steady/progress.py" "$R" "$D/sim.log" 16 512
(cd "$V/decode_steady" && python3 -B -c 'from check import audit, Path, sys; print(audit(Path(sys.argv[1]),8943,16,512))' "$R")
```

The last command requires completed UVM status and validates all traffic
counts. Keep the one-shot 512-position receipt separate from steady.json.
