# DOT mode preselection and APB timing

The chip keeps the MEM-preselected design. Trial A lost setup margin at
both corners. Its [patch](../synth/dc_fm_openroad/dot_preselect_trial.patch)
is an experiment. No synthesizable module in the production file list
changes. The 144-bit program, issue interval and pipeline timing stay intact.

## P0 snapshot on production RTL

On HC-202609011030 (WSL Ubuntu 24.04) the Step 0 run passed raw
Verilator 5.054 `-Wall` at both CDC settings, VCS X-2025.06-SP1
`chip_commercial` seeds 9501 through 9507 and the server self-test.
The same checks passed separately on trial A. Seed 9507 adds a
cycle-level DOT/APB test. It tracks the old configuration at the APB
ACCESS edge, the next registered value, and status at 0x098 before
and after NBA updates. The sweep includes the two reserved modes,
32 valid cycles, 32 bubbles, eight writes and 24 reads. It also checks
the soft reset, release and hard reset sequences.

The cumulative production RTL snapshot through the two residency runs
covers 37 of 44 VCS manifests, with 111 passes, 18 expected failures
and zero unexpected failures. The prior [LPX snapshot](LPX_DPI_RECOVERY.md)
accounts for 87 passes and all 18 negative tests. Repeated runs of the
same cases contribute once. The following additions account for 24 passes.

| Suite | New passes | Evidence |
|---|---:|---|
| chip_commercial | 1 | DOT status capture and reset, seed 9507 |
| turbo_pool, lowlat_pool | 4 + 4 | Existing small-pool manifests |
| onnx_vxm | 2 | Seeds 40517, 40518, CPython 3.11, ONNX 1.16.2, NumPy 1.24.4 |
| decode_batch | 4 | Additional score.py comparison with 8910 and 8912 |
| decode_pool | 6 | User counts through 16 |
| base_pool | 1 | 32 steps |
| decode_residency | 2 | Seed 8940, resident and matrix reload |

The 8940 resident and reload cases retired 32 requests each. Both checked
176,768 stage values and reported 100,608 transfers. Resident execution
took 356,222 cycles against 641,278 with reload. These are simulation
counts for this testbench. They do not measure wall-clock serving speed.
Excluded from this snapshot are turbo_pool64, decode_steady,
decode_rolling, scheduled_pool, tail_pool, stories_decode_stream and
tail_long. This count spans matching RTL with successive test revisions.
It does not represent a clean rerun of every historical suite.

## Paired chip result

Trial A decodes the two FP8 formats in parallel, preselects individual
lane values and uses a signed 29-bit prefix for 16 lanes. The maximum
magnitude of a lane is bounded by 225 shifted left by 16. The sum fits
within the signed 29-bit range. After mapping, bits 30 through 28 are
copies of bit 31. The endpoint checker requires the exact remaining
bits, the alias connections and every other register. This explains
the change from 87,536 to 87,533 D pins. No endpoint was unaccounted for.

Both runs use the predictive ASAP7 reduced-memory single-superlane
top, Yosys 0.53+81, identical cell libraries, the same tree insertion
policy and the same replayed SDC at 1200 ps. The chip figures below
use ideal clocks before placement without interconnect RC. They do
not replace routed estimates or establish a signoff frequency.

| Core metric | MEM baseline | Trial A | Change |
|---|---:|---:|---:|
| TT setup WNS (ps) | −955.0883 | −1042.9517 | −87.8634 |
| SS setup WNS (ps) | −2048.9241 | −2134.6685 | −85.7444 |
| TT failing endpoints | 12,482 | 12,489 | +7 |
| SS failing endpoints | 33,866 | 33,942 | +76 |
| TT hold minimum (ps) | +42.3979 | +42.3979 | 0 |
| SS hold minimum (ps) | +62.6402 | +62.6402 | 0 |
| Raw instances | 784,575 | 784,604 | +29 |
| Inserted buffers | 45,563 | 45,582 | +19 |
| Buffered area before ties (µm²) | 112,068.74718 | 112,077.07236 | +8.32518 |

The longest path moved from mode bit 2 to activation scale bit 6
through the zero-skip controls and arithmetic, ending at sum bit 31.
Both corners have zero reported slew and capacitance violations.
Trial A passed the reset recovery and removal checks. Its buffer-only
comparison checked 583,752 outputs with 4,957 inputs. This comparison
covers the inserted trees only. See `dot_preselect_trial` in
[ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json)
for input hashes, setup totals, host timing and proof identifiers.

The separate 16-lane module probe uses 120 ps of input delay, an
inactive reset and its own data fanout trees. It measured TT/SS setup
of −962.3410/−1987.4418 ps for the reference and −1039.7794/−2120.4812 ps
for A. It correctly predicted the direction here. The different launch
points and external loads prevent substituting its numbers for chip timing.

## Proof boundary

The stock RTL of a5fd3c1 and e814578 has the same DOT digest. A paired
VCS test compared 39,575 cycles, including 4,464 X/Z cases, reset,
invalid accumulation, saturation and all 65,536 byte pairs per mode
distributed over the lanes. The comparison checks compatibility with
the old engine. The separate [integer DPI oracle](LPX_DPI_RECOVERY.md)
provides independent arithmetic checks on production hardware.

The direct uncut RTL Formality job timed out after 240 seconds. A first
single-cut attempt also timed out. The completed comparison is a
two-state composition at P_LANES=16 with unrestricted mode.

1. Yosys SAT discharged 19 obligations covering 16 lane terms with
   signed bounds, zero and exception flags, the scaled NVFP4 product
   and an inductive reduction step.
2. An additional SAT check injects a permitted prefix and a signed
   lane value at an arbitrary iteration of the original source loops.
   It checks the actual casts and additions. Reducing the trial width
   to 28 in an isolated negative control produced a counterexample
   at iteration 11 with prefix 141627436 and term 49703.
3. Formality X-2025.06 checked all 269 consumer points with zero
   unmatched points. The 345 inputs include two shared, free 32-bit
   values at the final sum selector for the lane reduction and scaled
   NVFP4 product. The previous steps justify these cuts.
4. The evidence checker links both jobs by hashes, checks the probe
   sources against this checkout, and validates the proof objectives
   and comparison reports. The optional manifest arguments pin a
   specific archive. Fresh jobs generate different log hashes.

There is no direct chip RTL-to-gates LEC claim. The SAT results do not
prove four-state behavior, other lane counts or IEEE numerical accuracy.

## Trial B1 with parallel exponent decode

The [incremental B1 patch](../synth/dc_fm_openroad/dot_exponent_trial.patch)
launches exponent alignment from the raw inputs. It keeps isolation
on the multiplier mantissas and retains final lane zeroing. Unknown
isolation controls use the original four-state bit merge. It changes
neither the pipeline length nor the host interface.

The paired buffered chip runs used the same libraries and byte-identical
SDC. The two module probe SDCs match after removing timestamp comments.
The probe has its own clocked input ports and buffer placement in the
netlist. Its apparent improvement did not survive the full-chip map.

| Setup metric at 1200 ps | Production | Trial B1 | Change |
|---|---:|---:|---:|
| DOT probe TT (ps) | −962.3410 | −809.4789 | +152.8621 |
| DOT probe SS (ps) | −1987.4418 | −1757.8605 | +229.5813 |
| Chip core TT (ps) | −955.0883 | −1101.9359 | −146.8476 |
| Chip core SS (ps) | −2048.9241 | −2220.2271 | −171.3030 |
| Chip TT failing endpoints | 12,482 | 12,498 | +16 |
| Chip SS failing endpoints | 33,866 | 33,934 | +68 |

At SS the probe launches at activation scale bit 6. The chip launches
from the CSR zero-skip enable register. Both paths go through
`block_zero_skip_comb` and end at sum bit 31. The output of the cell
driving that net arrives at 514.6534 ps in the probe and 507.5340 ps
in the chip. Downstream delay is 2402.0932 ps through 51 reported cell
outputs in the probe and 2877.7223 ps through 60 in the chip. The gap
of 475.6291 ps occurs after the common signal. The traces have different
gate types and depths. This observation does not isolate one synthesis
or buffering choice as the cause. Future adoption decisions require a
paired chip comparison.

The B1 chip has 784,302 mapped instances excluding 654 scope markers.
The 45,630 inserted buffers bring cell area before ties to
112,053.54024 µm². Both host checks passed, core hold remained at
+42.3979/+62.6402 ps and both corners reported zero slew or capacitance
violations. The SS product reduction path gained 6.5696 ps while the
ICU, MBIST and product inputs lost 39.0527, 11.0799 and 7.3221 ps.
The setup regression rules out B1. See `dot_exponent_trial` in
[ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json).

The same two-CDC lint, seven chip tests, server self-test and 39,575-cycle
DOT differential check passed. The 19 local SAT proofs, the source-loop
step proof and the two-cut Formality comparison passed separately
against the same reference. The inserted buffer comparison covered
584,686 outputs. The endpoint census left no unaccounted endpoint.
The A trial's uncut timeout belongs only to A. No uncut equivalence
or routed timing claim is made for B1.

To replay B1 from a clean checkout containing this document, use the
commands below with fresh output paths. Immediately after applying
the A patch, run these additional commands in order before launching
any trial job. This updates the RTL and the pinned proof probes for
this specific trial. The reference remains the stock DOT.

```bash
git apply --check "$f/dot_exponent_trial.patch"
git apply "$f/dot_exponent_trial.patch"
```

## Trial C with sign before left alignment

C applies the sign to a nine-bit product before shifting left. A signed
25-bit term can hold either sign of an eight-bit product shifted by up
to 16. Right shifts still truncate the magnitude first. The 16-lane
reduction, two register boundaries, II=1 and external protocol stay
unchanged. All three timing trials share the original mode 5 behavior.
The separate subnormal-scale correction requires new evidence.

The same 1200 ps chip SDC, library inputs and tree insertion rules
were used on HC-202609011030 with one logical CPU for the flow. This is
the reduced single-superlane top with ideal clocks and zero wire RC.
The area sum uses mapped logic and added buffers before tie cells.

| Predictive ASAP7 metric | MEM baseline | C |
|---|---:|---:|
| Raw mapped instances | 784,575 | 781,084 |
| Added buffers | 45,563 | 45,331 |
| Area sum (µm²) | 112,068.74718 | 111,705.23862 |
| Timed core setup endpoints | 87,180 | 87,177 |
| TT setup WNS (ps) | −955.0883 | −747.3164 |
| SS setup WNS (ps) | −2048.9241 | −1672.6255 |
| TT failing endpoints | 12,482 | 12,490 |
| SS failing endpoints | 33,866 | 33,899 |
| TT sum of negative endpoint slacks (ps) | −1,330,152.7013 | −1,531,225.8970 |
| SS sum of negative endpoint slacks (ps) | −15,998,486.0020 | −16,351,516.3758 |

The worst TT path starts at `dot_act_scale_i[6]`. The SS path
starts at the register driving `csr_dot_mode[0]`. Both cross the
block-zero selector and end in the DOT sum bank. The SS report counts
57 cell outputs including launch, down from 67. Of those, 46 follow
the block-zero net and contribute 2254.2969 ps. The SS product input
and reduction gained 6.4658 and 0.7525 ps. MBIST, ICU and telemetry
lost 47.2077, 34.9029 and 0.4872 ps. TT/SS core hold stayed at
+42.3979/+62.6402 ps, with zero reported slew, capacitance, recovery
or removal violations. **C remains experimental.** Both corners gained
worst-path margin at the cost of more negative total slack and more
violating endpoints. These measurements precede placement and routing.

The signed-left test enumerated 8,704 two-state cases and 261,120
single-bit X or Z perturbations. SAT proved shifts through 16 and found
a counterexample for 17 with product 254. That out-of-range check is a
negative control. The engine differential test passed 39,575 cycles.
Both CDC lint configurations, seven chip cases, the service self-test
and three additional UVM positives passed. Both deliberate injections
triggered the expected failures. The old and new engines matched in
19 local SAT checks, one loop-step check and 269 Formality comparison
points with two sums cut. The separate buffer insertion comparison
covered 580,899 outputs. The endpoint census left no unaccounted pins.
These checks do not establish uncut chip RTL-to-gates equivalence.

The [machine-readable results](../synth/dc_fm_openroad/ppa_measured.json)
record the hashes and detailed counts under `dot_signed_trial`.
To replay C, apply the A and B1 patches in order at the point shown
below. Then apply the following commands before running the trial tests.
The standalone probe is optional for C and was excluded from this comparison.

```bash
git apply --check "$f/dot_signed_trial.patch"
git apply "$f/dot_signed_trial.patch"
bash "$f/run_dot_signed_left.sh" "$OUT/left"
python3 -B uvm_tb/vcs/run.py --jobs 1 --out "$OUT/extra" \
  lpx_mxfp8_dma high_intensity_cross_ref llm_accel_engines
```

## Replay

Use commit `b7ebf9665c8937d0a3adac16570be2f9ce18ed1b` for A, B1
and C. The [later numeric correction](DOT_E4M3.md) intentionally
changes mode 5 outputs. The proof scripts here bind the earlier RTL
and all six derived probes by digest.

Use a fresh detached worktree with the configured EDA environment,
a verified predictive ASAP7 library set and a new external output root.
Set OR_CPUS to one permitted logical CPU, supply STORIES_MODEL and
the usual Step 0 dependencies, and keep the original chip SDC for
the paired comparison. Run the following from that worktree.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
rtl=rtl/groq_mxfp8_nvfp4_dot_engine.sv
: "${OUT:?fresh absolute result directory}" "${OR_CPUS:?select one CPU}"
mkdir "$OUT"
bash "$f/run_step0.sh" "$OUT/stock"
bash "$f/run_dot_map_probe.sh" "$rtl" "$OUT/ref_probe"
git apply --check "$f/dot_preselect_trial.patch"
git apply "$f/dot_preselect_trial.patch"
bash "$f/run_step0.sh" "$OUT/trial"
bash "$f/run_dot_preselect.sh" "$OUT/vcs"
bash "$f/prove_dot_stage.sh" "$OUT/stage"
bash "$f/run_dot_rtl_lec.sh" "$OUT/cut" --sum-cut
python3 -B "$f/check_dot_composition.py" "$OUT/stage" "$OUT/cut"
bash "$f/run_dot_map_probe.sh" "$rtl" "$OUT/probe"
```

For the chip rerun, point OR_REPLAY_SDC at the frozen MEM map.sdc.
The reference and trial SDC SHA-256 must both match the recorded
digest. Keep the original map, logs and all replay directories separate.

```bash
: "${OR_REPLAY_SDC:?base chip map.sdc}"
export OR_REPLAY_SDC OR_FETCH_ROWS=1 OR_TREE_DIAGNOSTICS=1
export OR_BANK_ENDPOINTS=1 OR_ALL_SYNC_RESETS=1
bash "$f/run_asap7_7nm_signoff.sh" "$OUT/map" chip_map
raw="$OUT/map/chip_top_v2_lpx_7nm/groq_lpu_chip_top_mapped.v"
eco="$OUT/trees/groq_lpu_chip_top_mapped.v"
python3 -B "$f/insert_chip_trees.py" "$raw" "$OUT/trees" \
  --bank-taper --core-reset --cone-limit 18 --control-taper --row-inputs --all-data
bash "$f/run_chip_group_sta.sh" "$eco" "$OR_REPLAY_SDC" "$OUT/groups"
python3 -B "$f/check_chip_census.py" "$eco" "$OUT/groups"
bash "$f/run_chip_map_sta.sh" "$eco" "$OUT/dual"
bash "$f/run_chip_trees_lec.sh" "$raw" "$eco" "$OUT/buffers"
python3 -B "$f/check_chip_resets.py" "$OUT/dual" "$raw" "$OUT/buffers"
```
