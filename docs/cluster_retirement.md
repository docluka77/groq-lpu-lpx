# Eight-chip admission, computation and retirement

## Execution contract

`groq_matvec_cluster` drives the existing eight LPU instances through their
VLIW and DMA interfaces. It schedules one specific program. Each source
holds its destination, source-local row and 32-bit tag until valid and ready
are sampled together. The caller loads one 16-by-16 signed INT8 matrix into
MEM_W rows 0..15 and its activation rows above them. Wait for the last DMA
completion and PCS link-up before pulsing start. Keep the link delay fixed.

At an eligible issue slot, a round-robin arbiter at each destination can
reserve one of eight credits. A credit covers the entire interval from
acceptance to external retirement. A pop can fund a new issue at the same
edge. A blocked destination stops admitting work at eight reservations.
A source can miss at most seven eligible opportunities while continuously
requesting a destination. This bound counts opportunities, not wall time.
The sink must eventually provide ready for a delivery guarantee.

| Clock relative to acceptance | Operation |
| --- | --- |
| 0 | MEM_W reads the activation |
| 3, 4 | Clear and execute signed 16-by-16 MXM_W |
| 7 | VXM quantizes signed accumulators, divide by 32, ties to even, saturate to INT8 |
| 11, 12 | NIM send and PCS frame, optionally corrupt one bit |
| 15 | Deskew release after the configured link and possible replay |
| 23 | MEM_E writes received stream E0 at the tag's low ten bits |
| 24 | Read the just-written MEM_E address toward the west |
| 26 | Commit actual W15 SRAM readback to the destination queue |
| 27 or later | Oldest visible response retires on valid and ready |

For a fixed destination the issue interval is four clocks. Reservations
prevent two in-flight instructions from competing for that program's
receive slot. Source and tag are scheduled alongside the computation.
The data comes from the actual read port. The external consumer must use
the response, since the writeback address is scratch and can be reused.
Rearm inhibits new grants and waits for scheduled activity and buffered
responses to drain. Fatal status invalidates the epoch until reset.
Raw VLIW producers bypassing this service still have finite switch queues
and must enforce an admissible injection schedule. This test does not
promise losslessness for arbitrary raw NIM overload, fault bursts spanning
multiple replay attempts, retraining during flight or permanent sink stalls.

## Independent VCS/UVM ledger

The checker predicts winners and commit and retirement cycles from
request handshakes and consumer readiness. It checks all 128 payload bits,
source, destination, tag, order and stability during stalls. The PyTorch
fixture includes signed basis rows, rounding ties and both saturation
limits. Each CRC perturbation must appear on the predicted port at the
predicted clock, with zero unexpected CRC reports. Each affected result
must still meet its readback deadline.

| Stimulus | Accepted = committed = retired | Service cycles | Maximum retirement age | CRC faults |
| --- | ---: | ---: | ---: | ---: |
| Eight sources to chip 3 | 16384 | 92424 | 148 | 0 |
| Rotating destinations | 4096 | 2888 | 148 | 241 |
| Mixed hot and rotating traffic | 8192 | 33020 | 152 | 482 |
| Chip 0 stalled through clock 67999 | 2048 | 69444 | 67966 | 128 |

All four workloads reached eight outstanding reservations. In the last
run all eight senders suffered a CRC fault on their first request. The
seven unblocked destinations retired 1792 vectors before chip 0 reopened.
The blocked stream accepted exactly eight until then. Service cycles run
from the first eligible issue to the last pop, inclusive. They exclude
initial DMA and the final 40-cycle empty check.

The separate SAT harness proves the reset base case and a one-step
invariant from any legal retirement-port state. It checks admission,
rank decrease, count and pointer conservation, fault detection, held
responses and the 163-bit contents of a symbolic slot. A cover requires
full credits, pop, commit and grant together. The proof boundary is a
single port. A second proof starts with arbitrary fabric state, establishes
the inactive edge values and proves the first-hop valid and all 128 data
bits of all 16 east and 16 west channels for arbitrary injection and
consume patterns. VCS exercises the full compute and transport path.

## Autonomous block

`groq_causal_block` accepts eight streams of 16 tokens, hidden width 16,
in stream-major order. For each stream supply 16 rows each of X, Wq,
Wk, Wv, Wo, Wup and Wdown. One complete batch consumes 896 handshakes
and produces 128 tagged result rows. Input order determines stream and
position. The control FSM sequences all DMA loads, matrix issues,
retirements, scratch reuse, transposition of K and vector operations.
Rearming the matrix service never resets an LPU between stages or batches.
A dedicated sequential vector unit computes the following integer functions.

* Pre-norm truncates 128x divided by floor(sqrt(sum of squares + 16)).
* Causal attention masks future positions, rounds 4096 exp(-delta/8)
  to integer codes, then rounds normalized weights to Q5 with half-up ties.
* Residuals saturate to signed INT8. The feed-forward activation is ReLU.

UVM observes 14 boundaries including Q, K, V, QK transpose, masked Softmax,
AV, projection, both norms, both residuals and all three feed-forward
steps. The monitor predicts postprocessor latency (43, 49 or 17 clocks)
and checks every matrix readback at +26 and internal retirement at +27.
Two consecutive independent fixtures exercise the same hardware with
one initial reset. Fixture 88101 retired 128 outputs in 29474 clocks and fixture 88102 in
29460 clocks, including input bubbles and 406 and 408 held output cycles
respectively. Together the two batches compare 57344 lane results and run
524288 multiply-accumulates. The separate host-orchestrated test also perturbs
a retired Q before QK transpose and expects a mismatch there.

These are synthetic fixed-point fixtures and a new control and vector
extension. They do not measure production model accuracy, physical
frequency, or performance of a commercial LPU.

## Reproduction

Use VCS with UVM 1.2, PyTorch on CPU and a fresh output directory.
Yosys with the Slang plugin is required for the proof.

```sh
python3 -B uvm_tb/vcs/run.py cluster_matvec cluster_auto cluster_block groq_lpu_transport dragonfly_recovery pcs_recovery --out /path/to/new-run --jobs 1
bash formal/retire_port/run.sh
bash formal/retire_port/edge.sh
bash formal/retire_port/check_cluster.sh
bash formal/retire_port/check_cluster.sh --flat
```

The structural commands check the complete hierarchy with its RTL memory
models and the flattened design, respectively. They include no placement,
extracted parasitics, timing constraints or cell-library mapping.

The negative cases require specific errors for payload, route, timing,
interstage data and readback corruption. A timeout, a missing pass marker
or an unrelated failure cannot satisfy the corresponding positive run.

## Related end-to-end workloads

* [General SEND with explicit retry and interruption status](../uvm_tb/vcs/nim_retirement/README.md)
* [Stories260K exact integer head and host feedback](../uvm_tb/vcs/stories_head/README.md)
