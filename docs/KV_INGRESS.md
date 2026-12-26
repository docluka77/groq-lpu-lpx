# KV ingress, backpressure and ordered SRAM writes

The earlier chip could lose a one-cycle KV write when a scheduled
instruction used the same bank. The new interface reserves capacity
before accepting a block. Waiting for a bank does not pause the VLIW
schedule. The queue, the priority rules and the 144-bit instruction
format are project choices. The [architecture audit](GROQ_ARCH_GAP_AUDIT.md)
separates these choices from published TSP and LP30 behavior.

## External contract

Two scalar outputs were appended to `groq_lpu_chip_top`. Named-port
instantiations should connect both. Positional wrappers need two trailing
connections. An input source must keep valid, data, bank and address
stable until an edge with `kv_in_valid_i && kv_in_ready_o`.

| Event | Meaning |
|---|---|
| Input edge N | A legal bank with space, enabled engines and released core reset can accept a block. Five slots cover both in-flight and queued requests. |
| After edge N+3 | The quantizer presents vector, scale and promotion flag. The existing PMU counts quantizer results. |
| Edge N+4 | Earliest SRAM write. Sample HEMI at this first presentation. When blocked, retain the bank, row, hemisphere and 128-bit payload together. |
| Later writes | Oldest returned block goes first. A simultaneous enqueue and dequeue preserves order. A full queue advertises space one cycle after a commit. |
| Pending | `kv_pending_o` stays high from acceptance until every block has written or core reset cancels outstanding work. |
| Soft or external reset | Flush the queue and in-flight pipeline. A later software read must account for any destructive March operation. |

Results bypass an empty queue. With no contention the four-cycle
latency and II=1 are unchanged. Only the 128-bit quantized payload goes
to SRAM. The external consumer must capture scale and promotion metadata
on `kv_out_valid_o`. Treat configuration as stable until drain unless
intentionally selecting HEMI at the documented presentation edge.
This preserves the original timing of the FWHT and quantization controls.

The shared IMEM is indexed by SL0. The arbiter ORs per-side issue
indications across the superlanes. Scheduled MEM accesses have priority.
Writes wait for an awake target, both the CSR and the issued bank-sleep
mask, and MBIST enable to clear. DONE alone does not transfer ownership.
An actual KV commit takes the host write port on its selected side.
DMA can write the opposite side. A blocked dual-side DMA beat must wait
on both sides. A stalled KV head blocks younger KV writes even when
another bank is free. There is no bounded wait under permanent bank
contention. Avoid starting a non-overlapped DMA job inside an active
VLIW window. Bad DMA parity still requires explicit retransmission.

## Evidence

WSL Ubuntu 24.04, `HC-202609011030`. The archive is
`/home/ubuntu/groq_runs/recovery_e5565ee/kv01`. Each job used one CPU
on the shared affinity set 16–17, with single-threaded libraries and
no GPU. VCS X-2025.06-SP1 warned about the WSL kernel version.

- VCS ran both benches on 1, 2 and 4 superlanes, with inferred storage
  and the external compact ASAP7 RAM model. All 12 simulations passed.
  The KV scoreboard independently predicts Walsh-row results including
  a promotion-threshold equality, timing, write destination and data.
  Each configuration accepted 35 blocks and committed 30. Of five blocks cancelled by reset, three had presented a quantizer
  result and two had not. The 33 quantizer
  outputs therefore differ from the 30 commits. There were 14 input
  stalls, 49 blocked write cycles and 13 simultaneous input/write cycles.
  Fabric readback checked 24 words per lane, including all 96 words
  in each four-lane run. This is broadcast validation with a shared
  program. It does not implement staggered instructions.
- The second bench checks DMA backpressure, an interrupted burst,
  two-side atomicity, MBIST ownership through DONE, VLIW sleep and
  concurrent KV writes. Each configuration saw 7 accepted SRAM payloads,
  107 held cycles, 2 KV writes and 14 observed readbacks.
- Dual-CDC Verilator 5.054 `-Wall`, the Stories260K service and 18 VCS
  chip/cluster cases per storage binding passed. The chip bench now
  checks acceptance of both consecutive blocks and drain before readback.
- Yosys 0.53+81 checked queue safety by induction against a reverse
  arrival history at widths 134 (reduced chip) and 140. Each run used
  13 queries covering reset, outputs and state transitions for all six
  occupancies. The model supplies one result exactly four edges after
  each accepted request. The grant and returned data are unconstrained.
  This proves the queue under that contract, not the full SRAM or analog
  reset timing. A separate 3-bit instance passed 24 incremental base
  steps and four reachability checks. These include 12 consecutive
  full stalls followed by five distinct ordered writes. An initial
  single 24-step SAT query was stopped after six minutes. Its log
  remains in `proof1`. The replacement checks state and ports at every step.
- Formality X-2025.06 passed 813 points at 134 bits and 849 at 140 bits
  for each of DC X-2025.06-SP4 with native SVF and Yosys ASAP7.
  Zero unmatched points. DC uses class.db for structural comparison.
  These checks make no chip-level timing or equivalence claim.
- The STA reader distinguishes the original 751 core outputs from the
  new 753-output interface, checks all output loads and delays, and
  refuses old SDC replay on a changed port list. New maps request
  max/min checks per KV output at TT and SS. The 11 I/O and buffer-tree
  unit tests and the archived fetch report fault tests passed. Port
  unit tests are separate from native mapped timing evidence. See
  [the fresh 753-output measurement](KV_CHIP_TIMING.md) for the
  actual dual-corner results at `d28a409`.

## Replay

Configure the [Linux tools and external PDK](WSL_RECOVERY.md) and select
one available CPU in `OR_CPUS`. Start at repository root.

```bash
set -euo pipefail
f=$PWD/synth/dc_fm_openroad
mkdir "${run:?select a new run directory}"
bash "$f/run_step0.sh" "$run/chip"
for n in 1 2 4; do
  KV_TEST_LANES=$n bash "$f/run_kv_ingress.sh" "$run/inferred$n"
  KV_TEST_LANES=$n GROQ_CLAIM_ASAP7_MODEL="$ASAP7_PDK/verilog/fakeram7_2048x39.v" \
    bash "$f/run_kv_ingress.sh" "$run/external$n"
done
for width in 134 140; do
  KV_WIDTH=$width bash "$f/prove_kv_commit.sh" "$run/proof$width"
  KV_WIDTH=$width bash "$f/run_mxm_ctrl_lec.sh" "$run/dc$width" groq_kv_commit
  KV_WIDTH=$width bash "$f/run_mxm_ctrl_asap7_lec.sh" "$run/asap7$width" groq_kv_commit
done
(cd "$f" && python3 -B -m unittest test_chip_io test_chip_trees)
```
