# DOT scale gating and DMA write authorization

The run combines both RTL changes in a single one-superlane chip. The
144-bit issue format, register boundaries, scoreboard and two-cycle DOT
contract are unchanged. A new command can still enter every cycle. This
is a local microarchitecture choice. It does not establish the internal
implementation of a commercial Groq device.

## Datapath

* The 16 signed lanes feed fourteen 29-bit carry-save compressors in six
  layers (16 → 11 → 8 → 6 → 4 → 3 → 2), then one carry-propagating add.
  Each signed term fits in 25 bits. The exact sum lies in
  [−2²⁸, 2²⁸−16]. Sign extension is lossless.
* For a known block predicate, the regular lane products and the packed
  32-sublane sum use local zero detection. The block mask applies at the
  reduction output. The packed sum is masked before the E4M3 scale
  multiplication. The zero counters still see all skipped lanes, including
  16 or 32 for a fully skipped block. Unknown decisions retain per-lane
  four-state merging. A skipped block can toggle more internal logic.
  No dynamic energy saving is inferred.
* Each asynchronous FIFO row grows from 131 to 147 bits. The host writes
  16 byte-parity bits together with the beat. The eight-row preset adds
  128 storage bits. Neither the Gray pointers nor the handshake acquire
  an extra stage. The synchronous bypass computes parity locally. The
  TUSER injection stays after the read. DMA independently recomputes
  parity from the delivered bytes while decoding the destination and
  checking bank contention. Both broadcast grants share the same veto.
  A blocked or erroneous beat cannot write one side of a broadcast.
  A payload upset after FIFO entry is now detectable. Simple parity
  cannot detect every even-weight error or protect all metadata.

## Verification boundaries

All tests below ran in Ubuntu 24.04 on WSL 2, host `HC-202609011030`.
The frozen source starts at `f9de6f33725e59dfc5d2645d98a247b60c00d1b7`
with the three files identified in the receipt. Concurrent Git changes to
the native writeback and arithmetic audits were integrated outside that frozen directory.
CPUs 14, 15 and 17 carried serial VCS batches. CPU 16 carried the
full-chip backend. Smaller checks shared those affinity sets with one
worker and single-threaded numerical libraries. No GPU was used.

| Check | Evidence |
|---|---|
| External interface | Verilator 5.054 original `-Wall` in both CDC modes, VCS X-2025.06-SP1 chip commercial 7/7 and software server self-test |
| DOT differential | 39,575 cycles, all eight encodings, 65,536 byte pairs per mode, 512 packed and 4,096 mixed pairs, 4,464 X/Z cases, 500 saturated cycles |
| Scale and alignment | 262,144 independent E4M3 cases with zero failures. Signed alignment 269,824 cases, including 261,120 X/Z cases. Status SAT passed five properties, reached two witnesses and caught the exponent mutation |
| RTL composition | Original DOT to signed intermediate by 19 stage and one loop SAT checks plus 269 sum-cut Formality points. The CSA check proves 14 compressors, six forwards and the final add, and detects the carry mutation. The mask check proves the scale predicate lemma and four full-width first-stage cases. Its missing-lane mutation fails as intended |
| DC DOT | DC X-2025.06-SP4 `compile_ultra`, example `class.db`, native SVF. Formality X-2025.06 directly proved 164 registers and 105 outputs, no cuts or unmatched points. All 1,087 guidance commands accepted. These are functional results. The example library is separate from ASAP7 |
| AXI bridge | Old/new simulation retired 4,354 synchronous and 4,356 asynchronous beats. The asynchronous run discarded 16 beats on reset. A forced change to bit 37 produced syndrome 0x0010. Both bridge configurations passed sequential equivalence by induction from asserted resets. All outputs, including invalid data, are compared without forced corruption. Independent per-row parity induction, two covers and the existing 20-step synchronous BMC also passed |
| DMA | Direct RTL Formality against the frozen reference proved 833 points at address width 3 and 859 at width 16. Each had zero unmatched. Same-state SAT checked the grant contract, two witnesses and a one-sided broadcast mutation. All 512 binary and 261,632 X/Z control combinations agreed |
| ASAP7 DOT simulation | Real TT cell models, 8,192 zero-delay samples, 17 resets, all modes, 262,144 oracle checks. The injected accumulator fault failed at sample 3 as required |

The RTL composition proof links the original, signed, CSA and final DOT
sources by SHA-256. For the mask proof the two predicates can only differ
in mode 5. Each equal-predicate case allows all modes. Both unequal cases
exercise mode 5. The 256 stream bits, 16 scale bits and skip enable stay
free. The 40 exposed bits are the tree sum, zero count, block flag and
exception flag. The entire sequential suffix is byte-identical to the
CSA intermediate. SAT is two-state. X/Z evidence comes from simulation.

### Failures retained in the archive

The first DMA candidate used the raw parity syndrome as a veto.
The four-state input `101x00001` made the original west grant X and the
candidate grant 0. Qualifying the veto with payload valid fixed the
mismatch. The first batch also omitted the cached layer-0 inputs and
FWHT vectors. Those preparation failures remain in the first logs. The
final batch started from scratch with the original frozen vectors and
the ONNX environment. No old-candidate cases count toward its result.

The first asynchronous equivalence attempt passed the base case but
returned UNKNOWN for induction. Different hidden pointers can observe
identical data in equal rows. The proof now **asserts** that the reset
and pointer synchronizers, binary and Gray pointers, full/empty state,
payload state and every data row match. Only initial reset is assumed.
This digital model does not cover analog metastability, CDC skew, scan or
extracted delay.

## Engine-level ASAP7 equivalence

The synthesized netlist SHA-256 is
`eb1641a82ba535e333cc4c94edeba009edd37b767d68ff0382c9ec575d6d80d9`.
Formality with the original matching policy reported 133 passing, 20
failing and 113 unverified points with three unmatched RTL registers.
With duplicate-register merging enabled it matched the physical sign
register to RTL bit 28 and reported 232 passing, zero failing and 34
unverified points after the nine-minute verification limit. These
34 points are 29 sum bits and five count bits. **Formality remains
inconclusive for this library.** The independent sign SAT check proves
bits 31 through 28 agree at the D inputs and after capture. It reaches
both signs.

[The separate Yosys/ABC proof](../synth/dc_fm_openroad/run_dot_state_cec.sh)
uses the matching report only to propose which physical flop implements
which bit. It checks a complete relation between 164 RTL and 161 physical
flops. All have the same clock event and asynchronous active-low clear,
with gate SETN tied high and QN inverted. Reset establishes the relation.
For an arbitrary related state and arbitrary next inputs, both the
primary outputs and **every** RTL next-state bit must match. The three
redundant sign successors are compared individually with the same gate
successor. Their equality at the next edge is a proof obligation.

Both AIGs have 281 external inputs and 161 state inputs. Their named bit
orders must match before the comparison. Initial joint CEC attempts
timed out. Partitioning only the output literals, retaining all inputs
and ANDs, gave two complete passes on the same AIGs.

| Outputs | Bits | ABC result |
|---|---:|---|
| Sum and zero-count successors 19–56 | 38 | Equivalent, 666.20 s |
| Other successors and all top-level outputs | 231 | Equivalent, 0.22 s |

Inverting `successor[19]` yielded a concrete mismatch at that bit. The
two-state result covers the 16-lane DOT and the loaded combinational
Liberty functions with the checked DFFASRHQNx1 semantics. It excludes
delay, X/Z behavior and full-chip RTL-to-gate equivalence. The ABC times
are solver log times on a shared CPU and do not measure chip performance.

### Replaying the distinct checks

After generating `$O/dotMap` as below, run the following in the same
environment. Keep the original failure status in the log. ABC requires
a complete matched report and verifies the candidate relation even if
the FM verification status is inconclusive.

```bash
fm_rc=0
GROQ_FM_VERIFY_LIMIT=0:09:00 GROQ_DOT_MERGE_DUP_REGS=1 \
  bash "$s/run_dot_gate.sh" fm "$O/dotMap" "$O/merged" || fm_rc=$?
printf 'ASAP7 FM status %s\n' "$fm_rc"
grep -E '^Verification (SUCCEEDED|FAILED|INCONCLUSIVE)' "$O/merged/fm.log"
bash "$s/run_dot_state_cec.sh" "$O/dotMap" "$O/merged" "$O/cec"
```

## Complete regression and numerical checks

All 48 VCS suites rebuilt in fresh directories against the frozen
three-file overlay. The [case snapshot](../uvm_tb/vcs/snapshot_dot_dma.json)
records the original test names, seeds, manifest digests and log hashes.
The manifest commit identifies the test selection. The RTL hashes in
[the receipt](regression_dot_dma.json) identify the implementation.
[The auditor](../uvm_tb/vcs/audit_snapshot.py) checked the command lines,
expected diagnostics, test tags, UVM counts and all verdicts. All 137
positive cases passed. All 23 negative cases produced the specified
faults. These are 160 cases in total. The additional directed tests above
are excluded from that count.

* The two Stories260K implementations agreed byte for byte on seeds
  9710–9712, including all three 1,856-line traces from the older
  snapshot. Each matched 374,592 integer values. Both packed parameter
  images reconstruct correctly. Each implementation retained its own
  expected command and transaction counts.
* On seed 8910 the resident and network runs each retired 284 predictions
  and checked 145,408 logits. The network run counted 14,286,336 transfers
  and 297,632 replays. Their paired receipt matches every earlier field
  except the two log digests. The cycle counts are simulated cycles.
* The 16-way long tail retired all 8,192 requests in 512 batches,
  with 45,252,608 intermediate checks, 25,755,648 transfers and
  11,131,083 cycles.
* The independent native verifier stopped on the unsupported-kernel
  warning. The 48 compiles emitted 48 LINX_KRNL and 28 TFIPC warnings,
  the latter across 18 suites. The [prior port audit](REGRESSION_4AB2E8C.md#open-diagnostics)
  remains applicable. These results do not satisfy a zero-warning gate.
* The separate native receipt failed its exact FP32 check at 9710.
  Native and legacy tables match each other. After accounting for the
  explicit 9711 reuse of 9710, 345 of 420 floating statistics differ from
  the historical table with maximum absolute difference
  0.000003814697265625. The baseline, precision and equality checks were
  left intact. The cause remains unresolved. Integer agreement does not
  imply FP32 model fidelity or end-to-end hardware execution of Qwen.

Rebuild with the [full regression procedure](REGRESSION_4AB2E8C.md#rebuild-from-frozen-inputs)
using the integrated RTL and the preserved inputs. The ONNX environment,
FWHT vectors and layer-0 JSON must be selected explicitly. The latter had
SHA-256 `96d9c4dd565b62d229f82582eb5abb9a0eac8869793e0557ecfc5cf4b771c036`.
To recheck the original run, use its archive with this checkout.

```bash
v=uvm_tb/vcs
snapshot="$v/snapshot_dot_dma.json"
python3 -B "$v/audit_snapshot.py" "${N:?original archive}" "$snapshot" | cmp - "$snapshot"
python3 -B "$v/stories_decode_stream/audit_pair.py" \
  "$N/runs/stories_decode/stories_decode" "$N/runs/stories_decode_stream/stories_decode_stream" |
  python3 -B -c 'import json,sys
assert json.load(sys.stdin) == json.load(open("docs/regression_dot_dma.json"))["network_pair"]'
```

## Full-chip setup before placement

The reference is the [remeasured B map](CHIP_DOT_DMA_PROBES.md). B
uses the older default RTL from `4ab2e8c`. The RTL relevant to the
map was unchanged at `f9de6f3`. Both use the same ordinary tree
insertion options, ten TT/SS libraries, zero wire RC, ideal clocks
and SDC. The final column applies the twelve [address control taps](CHIP_BANK_ADDRESS_TIMING.md)
to the new netlist. All times are ps. Counts include one worst
path per timed core endpoint. Cell identifiers are local to a map.

| Core metric | B | Combined RTL | Combined + address taps |
|---|---:|---:|---:|
| TT WNS | −963.3474 | −694.9695 | −694.9695 |
| SS WNS | −2066.3027 | −1671.0244 | −1671.0244 |
| TT failing | 11,822 | 9,485 | 6,966 |
| SS failing | 33,938 | 34,048 | 34,048 |
| TT negative sum | −910,203.5971 | −454,605.8866 | −400,220.7715 |
| SS negative sum | −14,892,403.5949 | −15,063,250.0960 | −14,888,423.7203 |
| Core endpoints | 87,180 | 87,177 | 87,177 |

| Fixed path | TT B → combined | SS B → combined |
|---|---:|---:|
| Scale → DOT sum | −948.6329 → −641.4333 | −1979.9602 → −1526.3184 |
| Stream → DOT sum | −958.5628 → −672.6466 | −1999.7755 → −1559.6154 |
| CSR skip → DOT sum | −877.3680 → −694.9695 | −1936.6238 → −1671.0244 |
| FIFO → west grant | −131.9094 → +1.9655 | −809.4681 → −596.0581 |
| FIFO → east grant | −100.3551 → −17.2480 | −759.1314 → −627.6541 |
| FIFO → parity error | +437.0172 → +560.5829 | +44.2435 → +238.7387 |

Both target classes gained margin in the same implementation. The
worst launch is now `csr_dot_zero_skip_en` through local operand
isolation. The combined map has 110 additional failing SS endpoints
versus B, even though SS WNS improved by 395.2783 ps. The 12 address
taps improve 5,756 TT and 5,741 SS endpoints, with no slack reductions
at report precision on this same netlist. They improve the east grant
to +1.4566 TT and −596.7712 SS. The other five fixed paths retain
their reported values. The earlier *sibling plus address* experiment
still has fewer failing endpoints (6,617 TT and 33,920 SS) and smaller
aggregate deficits. It uses a different buffer policy and the earlier
DOT engine.

The Yosys 0.53+81 chip map contains 782,012 cells with library area
103,378.309020 µm². Of 88,415 endpoints, 88,367 are timed, 40 tied,
and eight are Gray crossings. All 1,176 FIFO storage D pins are in
the host domain. Each of the two buffer checks compared 4,894 inputs,
580,957 outputs and 45,317 buffers. Both structural collapse and
Formality passed. These checks preserve the raw mapped logic and
leave full-chip RTL-to-gate equivalence open.

The placement seed below is the **combined RTL** column. The address
tap variant has its own pre-placement STA and buffer LEC results.
Its numbers are excluded from all routed tables.

## Propagated-clock physical checks

The placement uses a 518.4 × 518.4 µm die. [Native OpenROAD](../synth/dc_fm_openroad/run_chip_native_grt.sh)
v2.0-17598-ga008522d8 ran with a single thread. A fresh process reads
the post-CTS database. Signal routing uses M2–M9 and clock routing
M4–M9 with a 25% capacity adjustment. TT is 0.70 V at 25 °C and SS
is 0.63 V at 100 °C. The clock periods stay at 1200 ps and 2400 ps.
All checks below use propagated clocks and global-routing parasitic
estimates. A 260 ps transition watch is created **after** the official
reports and exports for diagnostics only. No additional timing
exceptions were applied.

| Route | TT setup | SS setup | TT hold | SS hold | Slew / cap |
|---|---:|---:|---:|---:|---:|
| Initial | −1055.3905 | −2160.0662 | −470.4034 | −685.0477 | 1015 / 1 |
| Reset | −1054.4441 | −2158.9792 | −461.4768 | −675.1721 | 1003 / 1 |
| Delay | −1212.6233 | −2306.6301 | −88.1032 | −142.4514 | 24 / 0 |
| Trim | −1131.0946 | −2217.6152 | −15.1794 | 5.5559 | 25 / 0 |
| Leaf | −1132.7201 | −2219.1096 | 26.4951 | 20.6608 | 2 / 0 |
| Broad shortening | −1146.2665 | −2254.7083 | 24.1424 | 44.1120 | 29 / 0 |
| Two-net repair | −1137.3966 | −2224.2964 | 24.6836 | 31.2221 | 1 / 0 |
| Four-bit trial | −1127.7931 | −2223.4373 | 26.0770 | 44.0217 | 11 / 0 |
| Single-net control | −1171.8379 | −2263.3982 | 26.0770 | 44.0217 | 25 / 0 |

The [directed edits](../synth/dc_fm_openroad/run_chip_native_eco.sh)
start from the previous placed database. Each step routes the complete
chip again. The original route and all ECO attempts remain separate.

* **Reset.** All 61,427 original loads match. The original 5,208 buffers
  at depths 5–12 become 5,461 buffers at depth 7. SS recovery moves
  from −208.0434 to +344.8857 ps. Both netlists reduce to the same
  1,820,405 statements under the reset-tree check.
* **Delay.** The first data repair adds 37,373 buffers, including four
  reset-trunk spans and drive fixes. Nonpositive TT/SS min paths fall
  from 2,895/2,896 to 23/24. The 26-stage weight-bit 86 chain becomes
  setup-critical. Its added delay costs more setup slack than the
  initial reset-only improvement.
* **Trim.** Alternate launch reports expose four short PHY inputs,
  including paths hidden by the single worst launch per endpoint.
  Four input chains gain 11 or 12 stages and one internal D pin gains
  three. The first structural audit rejected a two-stage output pad
  buffer on `kv_out_scale_o[5]`. The parser now requires both BUFx12
  cells and checks the complete collapsed result, with negative tests
  for a wrong cell, a cycle and an invalid destination. A second audit
  of the same export passed.
* **Leaf.** The only clock edit replaces one BUFx8 by a BUFx16f
  at `clkbuf_13_4119__f_clk` on a 64-load branch. The checker verifies
  the exact old and new cell and both nets before comparing the
  remaining statements. Seven data pins and one DOT stream input gain
  local delays. Both hold checks pass. Two slew violations remain.
* **Broad shortening.** Starting at Leaf, 90 streams with measured
  min margin in both corners lose 420 interior BUFx2 stages, while
  drive repair adds 31 buffers. The worst setup launches move to
  bits 84 and 85. Slew and setup regress. The next branch restarts
  at Leaf. The minimum-delay searches per endpoint can omit launches.
  No missing bit is taken to have positive margin.

* **Two-net repair.** Eight buffers on the two remaining slew nets
  of Leaf leave one new transition violation at `lpx_eco_b17928/A`
  (334.29 ps versus 320 ps). The chip has 43,945 TT and 60,868 SS
  nonpositive max paths. Both min counts are zero. Recovery is
  +589.9449/+374.2723 ps and removal +135.5726/+210.0837 ps in TT/SS
  order. Area is 134,104 µm², wire length 9,023,010 µm, and TT
  vectorless power 299.530 mW.
* **Four-bit trial.** Additional single-source min queries for weight
  bits 84–87 give at least +472.0489 ps TT and +623.0165 ps SS before
  modification. Each of those four chains loses 12 of 26 stages. Six
  drive buffers are added on the earlier violating net. The worst
  launch moves to bit 5. WNS improves by 9.6035 ps TT and 0.8591 ps SS,
  but the number of slew violations rises to 11.
* **Single-net control.** From the same two-net checkpoint, keep all
  DOT chains intact. Apply the same six buffers on `lpx_eco_n17925`
  used by the four-bit trial. The original failing pin clears but the
  new routing produces 25 violating pins in the combined report
  (all 25 at SS, 14 of those also at TT). Both worst setup paths
  still start at bit 86. Relative to this control, the four-bit trial
  gains 44.0448 ps TT and 39.9609 ps SS with identical worst hold
  values. Rerouting also changes other nets, so these deltas include
  routing effects. Neither trial replaces the two-net checkpoint,
  which has the fewest electrical violations among routes passing hold.

| Fixed routed setup slack in ps, two-net repair | TT | SS |
|---|---:|---:|
| DOT scale to first-stage sum | −851.9980 | −1890.3248 |
| DOT stream to first-stage sum | −1137.3966 | −2224.2964 |
| DOT skip to first-stage sum | −989.2552 | −2052.8958 |
| FIFO address through west grant | −431.4158 | −1175.7184 |
| FIFO address through east grant | −392.1985 | −1144.3546 |
| FIFO address through error | +187.6366 | −244.4445 |

All nine routes have zero global-routing overflow. The FIFO paths
that were near zero before placement fail after routing. The routed
SS parity-error path is also negative. The projected 1200 ps cycle
remains out of reach on this mapping. Timing on a previous floorplan
cannot establish an improvement on this one.

A buffer or clock-drive comparison checks physical connectivity and
cell polarity at each step. It does not cover cell timing or prove
the rest of the SoC against RTL. Every complete report still fails
the 1200 ps setup gate. There is no detailed route, production DRC,
extracted SPEF, SDF or silicon frequency claim.

### What limits the routed chip

The [launch audit](../synth/dc_fm_openroad/chip_routed_launches.py)
checks product hashes, unique endpoints, search bounds, and the
identity and slack of the worst core path at each corner. On each
export it traces one overlap control and all 64 IMEM row-hit nets
through inverters to 65 distinct QN pins. The counts below use the
single worst reported launch per nonpositive max endpoint. A launch
can be hidden by a worse one. These counts describe exposure and
cannot predict the improvement from changing the drivers.

| Trial | Corner | DMA overlap | IMEM row hit | Other | Total |
|---|---|---:|---:|---:|---:|
| Two-net repair | TT | 25,802 | 16,222 | 1,921 | 43,945 |
| Two-net repair | SS | 26,723 | 16,468 | 17,677 | 60,868 |
| Four-bit trial | TT | 25,790 | 16,221 | 1,918 | 43,929 |
| Four-bit trial | SS | 26,578 | 16,452 | 17,995 | 61,025 |
| Single-net control | TT | 25,790 | 16,283 | 1,962 | 44,035 |
| Single-net control | SS | 26,576 | 16,468 | 17,742 | 60,786 |

The [chip arbitration logic](../rtl/groq_lpu_chip_top.sv) uses
`csr_dma_overlap_en` in the VLIW window, both bank conflicts and
`effective_icu_en`. Any local copy must preserve how a control write
affects dispatch and the two grant decisions on the same beat.
Moving only one consumer by a cycle risks changing arbitration.

The same audit also splits the directed data arrival times at named
pins. For the two-net repair, the DOT measurements start at the port
after external delay and input slew modeling. The split is the last
input delay-buffer output. FIFO measurements start at the read-pointer
QN and split at the driver of the named DMA write enable. Each
measurement ends at the capture D pin. All times are in ps.

| Two-net path | TT to split | TT remaining | SS to split | SS remaining |
|---|---:|---:|---:|---:|
| Weight bit 86, 26 buffers | 484.3401 | 2256.5511 | 746.3205 | 3265.5547 |
| Weight scale bit 6, 31 buffers | 612.9902 | 1862.0271 | 931.9625 | 2773.3907 |
| FIFO through west grant | 869.7742 | 676.5349 | 1254.1484 | 993.3272 |
| FIFO through east grant | 868.2728 | 641.3300 | 1251.7978 | 954.3884 |

On the SS weight path, the interval downstream of the input chain
alone exceeds the 1200 ps period. It includes distribution, cell and
wire delays through the first DOT stage. The FIFO path spends almost
another nanosecond after the grant. Both portions warrant attention
before another round of input buffering. These intervals describe
the original routed timing paths. New placements change net delays,
slew, hold constraints and the identity of the worst path.

## Replay the checks

Run from an isolated checkout on a licensed host, with the existing
site environment, `VIEWS`, `STORIES_MODEL` and `ASAP7_PDK` configured.
Use an assigned single logical CPU in `OR_CPUS` and an empty absolute
`O` outside the checkout. The historical intermediate scripts carry
their own review hashes and should run in their respective worktrees.

```bash
set -euo pipefail
: "${O:?}" "${OR_CPUS:?}" "${ASAP7_PDK:?}"
export OR_CPUS ASAP7_PDK OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 MKL_NUM_THREADS=1
export NUMEXPR_NUM_THREADS=1 PYTHONDONTWRITEBYTECODE=1 MAKEFLAGS=-j1 CUDA_VISIBLE_DEVICES=
taskset -pc "$OR_CPUS" $$
mkdir "$O" "$O/tmp"
export TMPDIR="$O/tmp" TMP="$O/tmp" TEMP="$O/tmp"
s=synth/dc_fm_openroad
b=f9de6f33725e59dfc5d2645d98a247b60c00d1b7
d=rtl/groq_mxfp8_nvfp4_dot_engine.sv
git worktree add --detach "$O/left" "$b"
git worktree add --detach "$O/qual" "$b"
git -C "$O/left" apply "$s/dot_signed_scale_trial.patch"
git -C "$O/qual" apply "$s/dot_signed_scale_trial.patch"
git -C "$O/qual" apply "$s/dot_csa_trial.patch"
bash "$O/left/$s/prove_dot_stage.sh" "$O/stageL"
bash "$O/left/$s/run_dot_rtl_lec.sh" "$O/cutL" --sum-cut
python3 -B "$O/left/$s/check_dot_composition.py" "$O/stageL" "$O/cutL"
python3 -B "$s/prove_dot_csa.py" "$O/left/$d" "$O/qual/$d" "$O/csa"
python3 -B "$s/prove_dot_scale_mask.py" "$O/qual/$d" "$d" "$O/mask"
bash "$s/prove_dot_sign.sh" "$O/sign"
bash "$s/prove_dot_status.sh" "$O/status"
bash "$s/run_dot_preselect.sh" "$O/pre"
bash "$s/run_dot_signed_left.sh" "$O/shift"
bash "$s/run_dot_e4m3.sh" "$O/e4"
bash "$s/run_axis_parity_diff.sh" "$O/axis"
sby --prefix "$O/axisF" -j 1 formal/axis_dma_bridge/axis_fifo_parity.sby
sby -d "$O/axisBMC" -j 1 formal/axis_dma_bridge/proof.sby
bash "$s/prove_axis_bridge_equiv.sh" "$O/bridge"
bash "$s/prove_dma_grant.sh" "$O/grant"
bash "$s/run_dma_grant_xz.sh" "$O/grant" "$O/xz"
bash "$s/run_dma_grant_fm.sh" "$O/dma3" 3
bash "$s/run_dma_grant_fm.sh" "$O/dma16" 16
bash "$s/run_step0.sh" "$O/step"
bash "$s/run_dot_dc.sh" "$O/dc"
python3 -B "$s/check_dot_dc.py" "$O/dc"
bash "$s/run_dot_map_probe.sh" "$d" "$O/dotMap"
bash "$s/run_dot_gate.sh" vcs "$O/dotMap" "$O/gateSim"
```

## Full-chip replay

The [fixed-source searches](../synth/dc_fm_openroad/probe_dot_dma.py)
require TT and SS core maxima to reproduce the independent group reports.
They use all 16 scale and 256 stream pins, or the identified CSR skip
flip-flop, ending on every retained first-stage sum D pin. For the FIFO,
the three binary address bits launch through the west or east DMA SRAM
write-enable net, or the separate parity-error net. The fourth bit tracks
wrap. Slack includes the path downstream of each selected net. These
queries change neither timing exceptions nor the clock period.

```bash
export OR_FETCH_ROWS=1 OR_TREE_DIAGNOSTICS=1 OR_BANK_ENDPOINTS=1 OR_ALL_SYNC_RESETS=1
export OR_THREADS=1 OR_REPLAY_SDC="${OR_REPLAY_SDC:?original chip SDC}"
echo "c88c96fd2e4e3bc3c6c54fc5626657a909d905aa2d1b2d1f96fbfc711b4452d3  $OR_REPLAY_SDC" | sha256sum -c -
bash "$s/run_asap7_7nm_signoff.sh" "$O/map" chip_map
raw="$O/map/chip_top_v2_lpx_7nm/groq_lpu_chip_top_mapped.v"
eco="$O/trees/groq_lpu_chip_top_mapped.v"
python3 -B "$s/insert_chip_trees.py" "$raw" "$O/trees" --bank-taper --core-reset \
  --cone-limit 18 --control-taper --row-inputs --all-data
bash "$s/run_chip_group_sta.sh" "$eco" "$OR_REPLAY_SDC" "$O/groups"
python3 -B "$s/check_chip_census.py" "$eco" "$O/groups"
bash "$s/run_chip_map_sta.sh" "$eco" "$O/dual"
bash "$s/run_chip_trees_lec.sh" "$raw" "$eco" "$O/buffers"
python3 -B "$s/check_chip_resets.py" "$O/dual" "$raw" "$O/buffers"
python3 -B "$s/probe_dot_dma.py" "$eco" "$O/groups" "$O/path"
```

The native launcher records the placement, propagated clock checkpoint
and M2–M9 global-route database. It returns the actual audit exit status.
A complete run with open timing or electrical violations returns 2.

### Directed placement and route

The primary GRT and all completed timing attempts in this measurement
return exit 2 from the STA checker. Preserve that status and verify
the receipt before using any failed-timing checkpoint for experiments.
A missing receipt, failed structural check or tool error stops the replay.

```bash
audit_route() {
    local result=$1 rc=0
    shift
    "$@" || rc=$?
    printf '%s timing checker exit %s\n' "$result" "$rc"
    [[ $rc == 0 || $rc == 2 ]] && test -s "$result/metrics.json" || return 1
    (cd "$result" && sha256sum --quiet -c products.sha256)
}
audit_route "$O/grt" bash "$s/run_chip_native_grt.sh" "$eco" "$O/grt"
route_edit() {
    audit_route "$O/$3" bash "$s/run_chip_native_eco.sh" "$1" "$O/grt" "$O/$2" "$O/$3"
}
route_edit reset grt resetA
route_edit delay resetA delayA
route_edit trim delayA trimA
route_edit leaf trimA leafA
route_edit shorten leafA shortA
route_edit polish leafA polishA
route_edit focus polishA focusA
route_edit polish polishA polishB
for id in polishA focusA polishB; do
    python3 -B "$s/chip_routed_launches.py" "$O/$id" > "$O/${id}_routed.json"
done
```

The final launcher includes added read-only directed diagnostics for
earlier checkpoints. Some historical runs predate those probes. Only
captured reports are included in the measurement. Regenerating the
design can change cell IDs or clock topology. The leaf and functional
checks intentionally reject unrelated mappings.

### Separate address-tap comparison

```bash
bank="$O/bank"
mkdir "$bank"
python3 -B "$s/chip_bank_address_tap.py" "$raw" "$eco" "$O/groups" "$bank/trees"
alt="$bank/trees/groq_lpu_chip_top_mapped.v"
bash "$s/run_chip_group_sta.sh" "$alt" "$OR_REPLAY_SDC" "$bank/groups"
python3 -B "$s/check_chip_census.py" "$alt" "$bank/groups"
bash "$s/run_chip_map_sta.sh" "$alt" "$bank/dual"
bash "$s/run_chip_trees_lec.sh" "$raw" "$alt" "$bank/buffers"
python3 -B "$s/check_chip_resets.py" "$bank/dual" "$raw" "$bank/buffers"
python3 -B "$s/probe_dot_dma.py" "$alt" "$bank/groups" "$bank/probe"
```
