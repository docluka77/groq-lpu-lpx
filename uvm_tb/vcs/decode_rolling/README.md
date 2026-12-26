# Rolling admission for the resident eight-chip model

[WSL replay and log validation](../../../docs/DECODE_REPLAY.md) covers both schedules, the two measurement windows and grant timing.

## Architectural cross-check

| Source | Implementation | Limit |
|---|---|---|
| [Think Fast, ISCA 2020](https://www.groq.com/wp-content/uploads/2020/06/ISCA-TSP.pdf) and [the LPU design overview](https://groq.com/blog/the-groq-lpu-explained) | The TSP organizes functional slices with deterministic movement. groq_matvec_cluster generates relative instruction slots for MEM, MXM, VXM and NIM. groq_lpu_top supplies the slice hierarchy. | RTL hand scheduling covers this workload. It does not reproduce the production compiler, full ISA, array geometry or all hazards. |
| [US11645226B1](https://patents.google.com/patent/US11645226B1/en) and [US12001383B2](https://patents.google.com/patent/US12001383B2/en) | Compiler planning and deterministic memory motivate the separation between variable admission and frozen tile service. groq_weight_store uses a deterministic bank permutation across nine pairs of single-port SRAMs. | The two MEM_W pages, 131 tiles and 128-bit shards are local choices. No commercial memory capacity or data layout is implied. |
| [ISCA 2022 multi-TSP](https://groq.com/wp-content/uploads/2024/02/GroqISCAPaper2022_ASoftwareDefinedTensorStreamingMultiprocessorForLargeScaleMachineLearning-1.pdf) and [US12277444B2](https://patents.google.com/patent/US12277444B2/en) | The multi-TSP system describes Dragonfly networking and software scheduling. Our decode case drives eight real model instances with the destination fixed to the following chip. The UVM checker verifies the source, tag, CRC and transfer cycle. | This route exercises a subset of the cluster. It does not cover arbitrary Dragonfly placement, cross-rack deskew or full bisection traffic. |
| [WO2026080715A1](https://patents.google.com/patent/WO2026080715A1/en), [US20240393825A1](https://patents.google.com/patent/US20240393825A1/en) and [US20260106693A1](https://patents.google.com/patent/US20260106693A1/en) | Synchronization, chip-to-chip rate matching and error handling are separate engineering topics. The project includes a synchronous network model and deterministic corruption injection. | +26 commit and +27 response are local assertions, not measured commercial link latencies. Independent physical oscillators and link variability still need separate models. |
| [US12340300B1](https://patents.google.com/patent/US12340300B1/en) | The execution model separates functional delay from stream transit. A full-precision value sent around the stream fabric must stay aligned with its valid bit. | The local accumulator snapshot repairs that alignment in this implementation. No patent evidence fixes the issue spacing at two clocks. |
| [US20250103679A1](https://patents.google.com/patent/US20250103679A1/en) | The filing describes tree reduction within tensor multiplication hardware. groq_head_reduce assembles signed bytes, adds four shard results per lane and uses a separate 32-way maximum tree. | A tree in the output reducer does not establish the same microarchitecture inside MXM. |
| [Orca, OSDI 2022](https://www.usenix.org/conference/osdi22/presentation/yu) | Iteration scheduling motivates replacing a finished user without evicting unrelated KV. A lane can prepare the next token while peers are retiring. | An independent serving-system reference. There is no evidence that Groq implements our dynamic mask scheme. |

## Operation

ROLLING, EARLY_ISSUE and DENSE are opt-in pool parameters. The default
maintains barrier admission. A grant owns its lane until the final
logit block handshakes. The next generation restarts that lane at
position zero. The active mask includes waiting users. The cohort mask
alone drives row compaction, shard routing and the reduction count.
Closing a cohort at tile 130 transfers its owners into the draining
mask. The next tile schedule freezes after the remaining final blocks
retire. An idle lane can already run its embedding and normalization
while the current matrix service runs. This preserves one shared
weight sequence. It retains a barrier for matrix execution.

The final weight reaches MXM at warm count 19. With local ping-pong
loading enabled, the first eligible request can use count 17 because
its accumulator clear occurs three clocks later. EARLY_ISSUE alone retains the four-clock issue grid.
The first request is still conditional on all eight links being ready.

DENSE switches the byte-plane service to even clocks. Three planes
carry each signed dot product. Successive requests use different
cycles for accumulator clear and execute, and for MEM_E write and
read. With the fixed one-hop permutation, zero injected wire delay
and an always-ready reducer, the response is consumed at +27. Up to
14 reservations overlap. Each of eight FIFOs grows from 8 to 16
entries of 163 bits, an extra 10,432 payload bits in the RTL.
The count excludes pointer logic. The 8-chip snapshot adds 4,096
bits before optimization. Physical area and frequency were not measured.

A failed VCS build with two-cycle issue and the live MXM accumulator
returned zero instead of 0xfffff219 at user 0, position 0, stage 2,
word 0 in seed 8941. The next clear had overwritten the accumulator
by the VXM consumption slot. P_SNAPSHOT aligns the 32-bit lane values
at +6 with the stream valid consumed at +7. Default configurations
continue using the live bus. This service leaves alternate cycles free
for immediate replay, with stress on the second request of every tile.
Extra wire stalls or arbitrary replay storms are outside this schedule.

## Reproduction

Use the Stories model and VIEWS paths described in ../decode_pool.
Choose new output directories for each invocation.

```sh
python3 -B uvm_tb/vcs/run.py decode_rolling --jobs 1 --out rolled
python3 -B uvm_tb/vcs/run.py decode_pool --jobs 1 --out legacy
python3 -B uvm_tb/vcs/decode_rolling/single.py rolled/decode_rolling single
python3 -B uvm_tb/vcs/run.py cluster_matvec decode_batch nim_retirement --jobs 1 --out legacy_links
bash formal/rolling/run.sh proof
bash formal/retire_port/run.sh
```

The 24-step formal harness extracts the mask expressions and transitions
for four lanes and an arbitrary final tile completion time. It assumes
at most one retirement from the draining set at each edge. Assertions
cover admission exclusivity, membership conservation and no load-time
grant. The simulation separately checks the actual tile, lanes and
prediction data. Seeds 8951 and 8952 replace lane u with reference
(u+7) modulo 16 after 1+(u modulo 3) positions. Seed 8952 also pauses
lanes and staggers start times. Seed 8941 keeps all lanes occupied.


The retirement proof runs for both credit depths. It checks reset
and one transition from an arbitrary legal state, including pointer
wrap, the full selected memory word, grant order and stability on
stall. It covers concurrent issue, commit and pop at full reservation.
It does not model the numerical pipeline or NACK generation.

To reproduce the four-cycle ablations, in an isolated copy only,
set .DENSE(0) in decode_pool/tb.sv and set the BATCH_II expected
interval to four. Set .EARLY_ISSUE(0) as well for rolling-only.
Keep ROLLING_TEST, the same vectors and seed 8941. Use check.run
with the alternate sim.log. For the original full barrier case run
decode_steady. The single-user comparison uses seed 8940. Fixed cases
load one image, retire 15 prompt positions and feed back 17 predicted
tokens. Report throughput from the last retirement at position 14
through the last at 31, excluding initial image loading. Gaps use each
individual lane's consecutive retirement times. P99 is nearest rank
over 272 gaps at width 16 and only 17 at width 1. The latter is a
sample maximum. Backpressure is cycle dependent, so changing issue
timing also changes observed stall counts. The dynamic test uses new
random draws on pauses and cannot support a paired speedup claim.

## Results

[Full receipts](rolling.json) use the same model image, layer files
and 16 reference streams at every width. All fixed-width 16-user runs
check 512 predictions, 262,144 logits and 2,828,288 intermediate
values. The protocol checker separately checks all 1,609,728 shard
transfers and 66,560 overlapped weight beats. Total cycles include
image loading and the final 40-cycle monitor window.

| Schedule | Total cycles at 16 | Feedback cycles at 16 | Tokens per Mcycle | Gap P50 at 16 | Gap P99 at 16 | Gap P99 at 1 | Ratio |
|---|---:|---:|---:|---:|---:|---:|---:|
| Barrier | 1,176,244 | 610,982 | 445.185 | 35,951 | 36,036 | 10,413 | 3.461 |
| Rolling only | 1,176,244 | 610,982 | 445.185 | 35,951 | 36,036 | unmeasured | n/a |
| Rolling and early issue | 1,124,619 | 583,470 | 466.176 | 34,317 | 34,397 | 8,282 | 4.153 |
| Rolling, early issue and II=2 | 722,043 | 369,701 | 735.730 | 21,752 | 21,848 | 7,600 | 2.875 |

Rolling alone moves 496 admissions forward but leaves all 512
retirement timestamps unchanged under saturation. Early issue helps
one user disproportionately. The denser matrix schedule reduces
the 16-user absolute P99 by 39.37 percent and increases aligned
feedback throughput by 65.26 percent over the barrier baseline.
These are cycle measurements, with no assumed clock speed.

Seeds 8951 and 8952 add 64 and 328 retirements, respectively.
Together they replace all lanes twice across two runs and check
45,064 injected CRC events in the two-clock mode. The variable run
uses 39 cohorts with 28 distinct masks and a grant-to-retire P99 of
32,877 cycles. The independent checker rejected separate edits to a
replacement source, a batch mask and a token ID. Compatibility suites
passed 19 positive tests and detected all five expected failures.
The long 16 by 512 mode uses seed 8943, a 512-step vector directory
and check.run with an explicit log path. The table only uses 32 steps.
