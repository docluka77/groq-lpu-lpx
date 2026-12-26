# Eight-entry IMEM predecode

The reduced LPX chip uses eight independent 144-bit instruction stores
with eight entries each. In the [prior pre-placement run](MXM_ZERO_TELEMETRY.md#full-chip-comparison-before-placement)
PC bit 98, the third low bit of the east MXM PC, reached APB through two
unbuffered inverters with more than 10 ns combined delay at SS.

[IMEM](../rtl/groq_lpu_imem.sv) now compares the **full 16-bit PC** to
the eight legal row numbers in parallel. The shared row enables drive
one parallel selection across a word. Preserving those eight nets per
slice through mapping avoids rebuilding a tree driven by the raw PC bits.
Missing rows and unknown PCs return the existing HALT with its slice ID
and raise the out-of-bounds flag in the same cycle. The selected word
retains X and Z in four-state simulation. Fetch has no new state, wait
cycle, valid gating or dependency on dispatch. The write edge, asynchronous
reset, PC, 144-bit ABI and compiler schedule are unchanged.

Only the 8-entry, 3-address-bit configuration uses this implementation.
Larger configurations retain the indexed read. The eight-chip cluster
tests exercise the 1,024-entry path. The full 65,536-entry depth limit
and truncation of host DMA writes before IMEM are separate boundary
issues outside this equivalence change. The tests use legal write addresses.

## Independent verification

The baseline is `85e3894`. Logs are in
`/home/ubuntu/groq_runs/recovery_e5565ee/imem01` on HC-202609011030,
WSL 2 Ubuntu 24.04.5. Runs used individual CPU affinities 16 or 17, one
numerical thread and no GPU. The full-chip mapper ran on 16 concurrently
with smaller checks on 17. The first two standalone simulations and
initial design exploration were on 16. Other local projects were active.
Tool installations and license settings were unchanged.

| Check | Result | Evidence relative to run root |
|---|---|---|
| [Independent VCS bench](../uvm_tb/vcs/imem_fetch/tb.sv), X-2025.06-SP1 | Both revisions passed 2,181,632 word and OOB comparisons each | `vcs_base`, `vcs_keep` |
| Original and revised RTL, Yosys 0.53+81 | 10,376/10,376 equivalent, including all 9,216 state bits, 1,152 instruction bits and 8 OOB bits | `eq/proof.log` |
| Direct row selection SAT | All eight one-hot-or-zero masks, exact row identity and OOB proved with all 128 PC bits free | `row_check` |
| DC X-2025.06-SP4 to Formality X-2025.06 | Native SVF and class.db, 10,376 passing points, no unmatched points | `dc_01` |
| ASAP7 mapping to Formality | 10,376 passing points including 9,216 flops matched by signature and all bundle/OOB outputs. 281 matched inputs | `cross_02` |
| Verilator 5.054 and VCS/UVM 1.2 | Both unfiltered CDC lint configurations, chip seeds 9501–9506 and service self-test passed | `chip`, `step.log` |
| Two programmable-cluster builds | Both 6/6. All 21 program files and six execution tuples match the previous builds. Stories260K full layer 569 cycles, 3 readbacks | `cluster` |

The independent bench iterates every 16-bit PC on every slice at depths
1, 7, 8 and 256. It checks combinational reads before and after a same-row
write, mixed legal and out-of-range addresses, disabled writes, reset priority,
per-bit X/Z addresses, a selected X/Z payload and walking ones. Sequential
RTL equivalence uses the same Yosys async2sync transformation on both
sides. Asynchronous reset behavior is checked separately in simulation.
VCS still reports the WSL kernel compatibility warning.

### Formality interpretation check

The first ASAP7 run (`cross_01`) stopped in RTL elaboration with
`FMR_ELAB-116` because the front end could not infer disjointness of
the nonconstant `unique case` labels. The [SAT check](../formal/imem_row_check.sv)
references each actual internal hit vector. A separate negative control
changed the address match to `a & 6` in a disposable RTL copy, creating
duplicate rows. SAT rejected that mutant in `row_negative`.

The cross-tool launcher runs the row proof first in a fresh directory.
Only the eight-row IMEM job permits the overlap diagnostic as a warning
after that proof. It keeps the default priority interpretation, retains
the diagnostics in the log and constrains no PC, data or compare point.
The explicit port correspondence is `slice * width + bit` for PCs and
bundles. Both ASAP7 attempts and the block timing run used the same gate
netlist SHA-256 `95f389e5857eb44e594ea41a94d0f1013494ef8c2f9a6e11a9ab1ca3e0a5204a`.
These are three separate block equivalence checks. They do not establish
top-level LEC.

## Standalone fetch timing

Yosys/ABC and OpenSTA 2.6.0 used the same predictive ASAP7 RVT libraries,
1,200 ps clock, 120 ps input and output budgets, an INVx1 input driver
and 5 fF output loads for each variant. This experiment times PC inputs
to instruction outputs with ideal clocks and no interconnect or buffering.
It excludes the ICU, steering logic, counters, APB and routing. Extreme
loads on the original mux tree exceed normal cell characterization.
Only the relative changes of this probe should inform design selection.

| Search | TT old (ps) | TT new (ps) | SS old (ps) | SS new (ps) |
|---|---:|---:|---:|---:|
| Worst of all 128 PC bits | −12155.0820 | +362.7164 | −9913.3145 | +21.8465 |
| PC[98] | −10169.8135 | +408.8063 | −9505.7920 | +98.3327 |
| PC[101] | +536.3690 | +379.3112 | +283.2663 | +43.1829 |

Mapped cell area dropped from 6,594.92766 to 5,902.75674 µm² (10.50%).
Both mappings have 9,216 storage flops. The worst SS launch moves from
PC[2] to PC[119]. PC[101] loses 240.0834 ps at SS. A split low-bit decode
with a final range check reached −2,079.2000 ps in the same SS search.
The full comparison without preserved row signals reached −233.3305 ps.
The first scratch split implementation did not elaborate. The corrected
variant, exploratory logs and final replay are retained under
`split`, `split2`, `onehot`, `early` and `timing`.

## Reproduction

Use the [configured WSL shell](WSL_RECOVERY.md#environment-and-replay)
and select one available CPU in `OR_CPUS`. Each output directory must be
new. The equivalence and timing scripts read the baseline with Git.

```bash
set -euo pipefail
flow=synth/dc_fm_openroad
run=$(mktemp -d "$GROQ_RUNS/imem.XXXXXXXX")
git show 85e3894:rtl/groq_lpu_imem.sv > "$run/reference.sv"
bash "$flow/run_imem_fetch.sh" "$run/ref_vcs" "$run/reference.sv"
bash "$flow/run_imem_fetch.sh" "$run/vcs"
bash "$flow/prove_imem_fetch.sh" "$run/eq"
bash "$flow/prove_imem_rows.sh" "$run/rows"
bash "$flow/run_mxm_ctrl_lec.sh" "$run/dc" groq_lpu_imem
bash "$flow/run_mxm_ctrl_asap7_lec.sh" "$run/asap7" groq_lpu_imem
bash "$flow/run_imem_timing.sh" "$run/timing"
```

## Full-chip comparison before placement

At the same 1,200 ps core and 2,400 ps host periods, the worst MXM PC
path to APB improved **9,512.2452 ps at SS**. It still misses setup by
1,253.2489 ps. The single PC101 search alone got worse. PC98 was the
previous worst launch and PC101 now sets the limit in both corners.
All three APB searches end at `csr_prdata_o[29]`.

The original map has the zero-count change (`85e3894` source tree).
The new map contains the IMEM change (`164467d`) and the same SRAM as
the original. SHA-256 checks cover each RTL input against the commit.
Both use `chip_top_v2_lpx_7nm`, one superlane and the reduced FF memories.
The input comparison checked the SDC, ten Liberty files, path selectors,
tie handling and OpenROAD version. All delays are setup slack in ps.
A positive delta means a gain. The APB searches cover bits 29 through 24.
The seven searches overlap.

| Directed search | TT old | TT new | Δ TT | SS old | SS new | Δ SS |
|---|---:|---:|---:|---:|---:|---:|
| PC101 → APB | -269.7178 | -420.7726 | -151.0548 | -1016.1977 | -1253.2489 | -237.0512 |
| Any MXM PC → APB | -10954.1367 | -420.7726 | +10533.3641 | -10765.4941 | -1253.2489 | +9512.2452 |
| Any launch → APB | -10954.1367 | -420.7726 | +10533.3641 | -10765.4941 | -1253.2489 | +9512.2452 |
| MBIST launch | -11090.8584 | -10633.5049 | +457.3535 | -10772.8779 | -9596.9121 | +1175.9658 |
| Through ICU enable | -9253.9570 | -9196.4141 | +57.5429 | -8822.5664 | -7049.6865 | +1772.8799 |
| Into registered product | -78037.7734 | -78037.7734 | +0.0000 | -37199.9883 | -37199.9922 | -0.0039 |
| From registered product | -90.7785 | -94.4796 | -3.7011 | -758.6248 | -763.5652 | -4.9404 |

The [load audit](../synth/dc_fm_openroad/chip_imem_loads.py) counted
706 → 3 directly attached input pins on PC98. The largest of the 128
positive PC nets fell from 841 to 6. All 64 row enables and 280 physical
fanout anchors were located in the new map. These counts exclude loads
behind inverters and decoders. Two cells still add 487.9225 ps (OR3) and
500.5180 ps (OR4) along the SS PC101 path. Neither MXM activation bus
is in the combinational APB fan-in in either map.

Yosys counted 785,122 → 773,249 standard cells excluding 647 scope
markers in each map. Cell area fell from 103,749.23880 to 102,943.27098
µm². OpenROAD area with ties fell from 108,775.4022 to 107,972.4524 µm².
The new mapping and STA runs used CPU 16 and peaked at 4,637,744 and
3,695,128 KiB RSS. Wall times were 20 min 13 s and 1 min 42 s.

**All seven searches fail in each corner.** Ideal clocks, unbuffered
high fanout and missing wire RC make these measurements unsuitable for
frequency estimates. In particular, the product input delays extrapolate
beyond characterized loads. Physical setup, hold, electrical limits and
full-chip equivalence remain open. The [global route](CHIP_ASAP7_DUAL_CORNER.md)
still refers to the earlier RTL.

For replay follow the [paired mapping procedure](MXM_ZERO_TELEMETRY.md#reproducing-the-measurements)
with separate trees at `85e3894` and `164467d`. Run the following audit
from a tree containing the script. The local run directories are
`../map01`, `../sta_new01`, `map` and `sta` relative to `imem01`.
The exact paths, hashes and deltas are in
[`chip_imem_8row_mapped_comparison`](../synth/dc_fm_openroad/ppa_measured.json).

```bash
python3 -B "$flow/chip_imem_loads.py" "$BASELINE_MAPPED" >"$run/loads_baseline.json"
python3 -B "$flow/chip_imem_loads.py" "$new" >"$run/loads_candidate.json"
```
