# PCS, switch and RealSync review

## What failed and what changed

1. In groq_c2c_serdes_pcs an empty-slot NACK prevented a TX grant but
   advanced the sequence and wrote history. The next accepted frame could
   skip sequence zero. Both the new-frame selector and replay history now
   require the handshake. A separate CRC fault used to advance the TX
   scrambler but leave the RX mask one frame behind. Each received data
   block now consumes its mask, including one rejected by CRC. The paired
   cluster mask tracker follows the same rule. Sync-header damage and a
   disappearing physical block require separate link recovery.
2. The eight-chip switch already chooses from post-delay links. Its reverse
   path nevertheless also NACKed the preceding source for a destination.
   At 13,995 ns seed 8841 expected source mask 0x01 and observed 0x11.
   Only the winner of the current beat now gets registered feedback.
3. The previous scoreboard checked only fixed-priority winners. A second
   monitor found 23 data arbitration losses in the same trace. Each source
   now holds up to four post-delay frames, including destination, timestamp
   and CRC-8, with transparent bypass on an idle port. A full grant can
   admit a replacement on that edge. Overflow and a NIM pulse offered to
   an unavailable PCS feed cluster_realsync_err_o. The NIM has no ready
   input. Static schedules must respect this bounded buffering.
4. A valid arrival exactly at timestamp + flight time used to wait for
   the 16-bit clock to wrap. On the original NIM, seed 1354 missed its
   first such release at cycle 36. The new direct path consumes no slot
   and cannot evict a future frame. A previously queued release has
   priority if two frames target the same cycle. The single-port contract
   requires distinct scheduled release cycles, timely arrival and
   sufficient deskew capacity.

## Reproduction

Use the repository's VCS/UVM and DPI environment with a new OUT directory.
The formal scripts use Yosys with the slang frontend.

```bash
bash formal/pcs_window/run.sh
bash formal/pcs_window/switch.sh
bash formal/pcs_window/ontime.sh
python3 -B uvm_tb/vcs/run.py pcs_recovery groq_c2c_pins dragonfly_recovery --jobs 1 --out "$OUT/link"
python3 -B uvm_tb/vcs/run.py groq_pc_program dual_pc_test groq_lpu_transport --jobs 1 --out "$OUT/transport"
python3 -B uvm_tb/vcs/run.py vxm_arithmetic vxm_nim high_intensity_cross_ref onnx_vxm --jobs 1 --out "$OUT/ops"
```

The PCS black-box check covers 13 clock samples including reset. The
arbitrary-state transition check observes the TX count, a symbolic history
entry and the RX mask. The switch proof compares an arbitrary legal ring
with a four-element ordered queue through one transition, including
all 189 bits, occupancy, overflow and retained contents. Reset establishes
the empty ring. The on-time proof checks background receive, given the
CRC result, when no stored entry already owns that target. A
`-falsify -prove hit 0` counterexample is a required cover witness.
Only the safety queries use `-verify`.

## Evidence from the regression

* Each PCS recovery seed sweeps all 128 payload bits with scrambling off
  and on. The two seeds also check four-beat Go-Back-N bursts.
* The on-time LPU test released and delivered 140 good frames and
  rejected 128 corrupt frames. It includes arrival with all four slots
  occupied. The other pin tests exercise holes, capacity, CRC and wrap.
* The eight-chip run checked 3,118 DPI cycles and 2,145 payload comparisons.
  Independent monitors matched 288 reverse responses, including 75 source
  changes. They checked all 2,832 input data frames at the switch grant
  boundary. Seven queues reached occupancy one. No blocked NIM offers
  were observed. The switch contention counter includes training blocks,
  with 23 data wait events. Peak congestion above this trace is covered
  by the FIFO transition proof only.
* There were 318 cycles with at least one deskew release. That counter
  ORs eight lanes and counts cycles. It cannot establish end-to-end
  delivery to eight independent application consumers. The physical
  grant count includes replays. Sustained oversubscription, stale NACKs
  outside the two-bit replay window and arbitrary late traffic are
  outside the lossless operating contract.

The VXM/NIM and high-intensity C++ models originally enqueued an on-time
arrival too. They reported mismatches after the direct path was fixed.
Both now compare elapsed time modulo 65,536 with the flight budget and
distinguish a buffered release from a direct delivery. CRC checks and
negative-control seeds were retained. The external pin test derives its
expectation from the target cycle and also checks the downstream stream.
