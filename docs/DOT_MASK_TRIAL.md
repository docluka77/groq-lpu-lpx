# Delaying the packed FP4 block mask

Keep [S](DOT_SCALE_TIMING.md) as production RTL. Trial E2 improves the
worst path and reduces area. It also increases the number and aggregate
size of setup violations at both corners. In a skipped-block stress test
it switches an internal sum that previously stayed at zero.

## What changed

The first [patch](../synth/dc_fm_openroad/dot_signed_scale_trial.patch)
rebases the [signed left alignment](DOT_PRESELECT.md#trial-c-with-sign-before-left-alignment)
experiment onto the corrected mode 5 implementation at `a01898d`.
Call that intermediate version C+. The earlier C results predate the
[scale correction](DOT_E4M3.md).

The [second patch](../synth/dc_fm_openroad/dot_mask_trial.patch) makes
the packed E2M1 reduction independent of a known block skip decision.
It preserves local zero detection and masks the 14-bit sum before **both**
the extended output and the mode 5 scale multiplier. Telemetry still
counts all lanes as skipped for a skipped block. For an X or Z decision
the source retains the original conditional merge on every product.
Otherwise equal and opposite terms could cancel and hide an unknown.
There are no new stages or instruction fields.

## Same chip and constraints

The two flat netlists use the predictive ASAP7 reduced-memory,
one-superlane chip, 1200 ps period, identical SDC and timing inputs,
and the same buffer insertion policy. Yosys 0.53+81 and OpenSTA 2.6.0
ran on logical CPU 16 of WSL host HC-202609011030. Timing uses ideal
clocks and zero wire RC before placement. The TT and SS core setup
groups each contain 87,177 endpoints on E2.

| Core group | S | E2 | E2 minus S |
|---|---:|---:|---:|
| TT setup WNS (ps) | −986.5133 | −653.6183 | +332.8950 |
| SS setup WNS (ps) | −2114.5181 | −1533.6987 | +580.8194 |
| TT negative sum (ps) | −1,332,967.8835 | −1,433,946.3463 | −100,978.4628 |
| SS negative sum (ps) | −15,993,108.0850 | −16,201,649.8299 | −208,541.7449 |
| TT failing endpoints | 12,499 | 12,508 | +9 |
| SS failing endpoints | 33,946 | 33,951 | +5 |

The worst E2 paths reach the same sum register at
`gen_lpx_engines.u_lpx_dot.tree_sum_comb[31]`. TT starts at the input
`dot_act_scale_i[6]` and SS at the register driving `csr_dot_mode[2]`.
Core hold remains +42.3979 ps TT and +62.6402 ps SS. Both corners
report zero transition and capacitance violations. The 781,171 mapped
instances occupy 103,393.47222 µm². Adding 45,308 buffers brings the
total to 111,689.08398 µm² before ties, down 372.15450 µm².

[Launch and capture labels](../synth/dc_fm_openroad/group_chip_slacks.py)
help explain the tradeoff. Named DOT captures improve from −40,972.9533
to −33,085.1347 ps TT and from −116,896.6901 to −102,834.1348 ps SS.
Meanwhile, named FWHT captures lose 29,800.5880 ps TT. The largest TT
set from one launch pin changes from 11,513 endpoints on IMEM fetch
slice 1 row 2 to 11,520 on row 5. Their negative sum changes from
−1,090,521.6381 to −1,167,182.0873 ps TT. The same E2 pin launches
the worst SS path to all 11,520 of these E2 endpoints, whose SS sum
is −8,645,392.0083 ps. We can label 576 east and 576 west bank
read-data captures. The other 10,368 stay unclassified. Flat instance
IDs are local to each netlist. These populations can overlap other
classifications and do not prove a causal connection to the DOT logic.

## Checks and limits

* S to C+ passed 19 stage SAT proofs, one reduction loop proof and
  269 Formality compare points with the arithmetic cut. The composition
  checker binds both steps to the same RTL hashes.
* The C+ to E2 miter compares the packed reduction with unrestricted
  activation and weight streams and an independent block condition.
  It includes the signed 14-bit sum, its extension and lane flags.
  Removing the final mask produces a counterexample. The four-state
  simulation passed 7,172 vectors, including unknown controls and
  cancellation.
* The two whole DOT RTLs S and E2 agreed for 39,575 VCS cycles,
  including 4,464 X/Z cases. The independent mode 5 sweep passed
  262,144 samples. Its port trace is byte-identical to S.
* Raw Verilator `-Wall` passed with CDC off and on. VCS X-2025.06-SP1
  passed 7/7 chip tests and three additional suite cases. Two fault
  injections failed with the specified tags. Server self-test passed.
* Formality X-2025.06 passed all 580,437 comparison points on the
  buffer tree cut. The census accounts for all 87,533 DFF data pins.
  The worst TT/SS recovery margins are +959.2590/+846.9275 ps and
  removal margins are +133.3149/+201.4131 ps. Uncut full-chip
  RTL-to-gates equivalence remains open.

Across 4,096 changing input pairs with skip asserted, the settled
14-bit sum before the final gate changed by 28,402 bit transitions
on E2 versus zero on C+. This is a stress observation on one RTL
signal. It omits internal glitches, capacitance, clock power and
physical parasitics. It cannot quantify chip power or energy.

## Replay

Use a clean detached worktree with the checked-in patches. Set
`ASAP7_PDK`, the EDA environment and a fresh absolute output path in
`OUT`. Set `OR_CPUS` to one available logical CPU. Each command creates
its own output directory. Keep C+ intact through the composition check.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
rtl=rtl/groq_mxfp8_nvfp4_dot_engine.sv
mkdir "$OUT"
git apply "$f/dot_signed_scale_trial.patch"
cp "$rtl" "$OUT/signed.sv"
bash "$f/prove_dot_stage.sh" "$OUT/stageCS"
bash "$f/run_dot_rtl_lec.sh" "$OUT/cutCS" --sum-cut
python3 -B "$f/check_dot_composition.py" "$OUT/stageCS" "$OUT/cutCS"
git apply "$f/dot_mask_trial.patch"
bash "$f/prove_dot_mask.sh" "$OUT/signed.sv" "$OUT/maskE2"
bash "$f/run_dot_preselect.sh" "$OUT/simE2"
bash "$f/run_dot_e4m3.sh" "$OUT/scaleE2"
bash "$f/run_step0.sh" "$OUT/stepE2"
python3 -B uvm_tb/vcs/run.py --jobs 1 --out "$OUT/uvmE2" \
  lpx_mxfp8_dma high_intensity_cross_ref llm_accel_engines
```

Follow the [chip replay](DOT_PRESELECT.md#replay) with E2 as the
candidate and S as the baseline. Keep the same SDC and tree options.
Use [the attribution command](DOT_SCALE_TIMING.md#reproduction) on the
buffered candidate. See `dot_mask_trial` in
[ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json) for
source, netlist and constraint digests, directed paths and coverage.
The local run root is `/home/ubuntu/groq_runs/recovery_e5565ee/dot01`.
The physical receipts have the suffix `E2`. The composition receipts
have the suffix `CS`. No place, route or signoff result is attached.
