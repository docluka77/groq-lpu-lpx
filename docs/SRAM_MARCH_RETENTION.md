# March comparison through SRAM retention

The eight-row SRAM now decodes the enabled March command while checking
power state. The FSM and storage ports still require `sram_ready`. Other
depths keep the original command decode. This changes no instruction,
scheduler latency, APB contract or March step count. The reduced block
still needs 88 active clocks per sweep.

## Two failures reproduced on the old RTL

A read and its comparison occupy separate active clocks. Light or deep
sleep freezes the March state but clamps the synchronous data output to
zero. At wake-up the old comparison used that zero. These two VCS runs
use `164467d`, zero-based active beats and light sleep.

| Data before clamp | Pause after | Compare | Expected sticky fail | Old result | Log |
|---|---:|---:|---:|---:|---|
| A bad nonzero row, M1 expects zero | 14 | 15 | 1 | 0 | `failed_base/sim.log` |
| A good all-ones row, M2 expects ones | 24 | 25 | 0 | 1 | `false_positive/sim.log` |

The [macro](../sram_ip/groq_sram_macro_sp.sv) now saves one verdict
and a valid bit on the first sleeping edge after a valid pending read.
The sticky output changes on the original active comparison beat. A
second clamped edge cannot overwrite the sample. Reset or cancellation
discards the pending result. This correction applies to all depths.
Shutdown clears the spare. No data retention through actual power loss
has been established.

An earlier attempt to remove both qualifications from command decode
allowed a row-zero write under unknown ownership (`xnegative/vcs`).
Keeping explicit `mbist_en` fixed that case. The directed X/Z checks
cover suppressed accesses. They do not define an unknown-input FSM
protocol.

## Evidence

Run root is `/home/ubuntu/groq_runs/recovery_e5565ee/sram01` on
HC-202609011030, WSL 2 Ubuntu 24.04. Jobs used one CPU each on 16 or 17,
one numerical thread and no GPU. Other local projects were active.
VCS X-2025.06-SP1 reported its kernel compatibility warning and a shell
file-descriptor diagnostic during the build. The runners check explicit
test completion markers because the simulator can return zero on a fatal.

| Check | Observed result | Run |
|---|---|---|
| [Cycle scoreboard](../uvm_tb/vcs/sram_row_control/tb.sv), inferred array | 7,007 cycles per revision, 3,577 reads, 3,336 writes, 512 masks each on array and spare, 87 abort points, three completed sweeps | `release_probe/{original,candidate}/vcs` |
| [Pause and resume](../uvm_tb/vcs/sram_row_control/pause.sv) | 162 sweeps including 81 with a fault. 40 read positions × two modes × clean or injected, plus two uninterrupted runs | `release_probe/candidate/pause` |
| [Repeated retention](../uvm_tb/vcs/sram_row_control/depth.sv) | Depths 1, 7, 8, 256, 1,024, 2,048. Each of inferred storage and ASAP7 behavioral pair passed 12 completed sweeps with 33,440 interruptions, plus 12 cancellation/reset cases | `depth01` |
| [Yosys SAT](../formal/sram_row_check.sv) | Four checks passed for the 8×72 inferred model | `final_eq/proof.log` |
| DC X-2025.06-SP4 and Formality X-2025.06 | Native SVF, class.db, 810 passing points and zero unmatched | `release_dc` |
| Yosys to Formality | Actual timing probe netlist, 814 passing points and zero unmatched. 96 matched primary inputs | `release_lec` |
| Integration | Verilator 5.054 unfiltered `-Wall` CDC off/on, chip 6/6, default and INT8 clusters 6/6 each, service self-test. All 21 program hashes and six execution tuples unchanged | `reg` |

Each injected error comes from redirecting M0 to the spare while leaving
a marked physical row. In the repeated case each read is interrupted by
light and then deep sleep before a single active comparison. Full-word
writes were used. The two-macro ASAP7 binding at this revision ignores
primary-row byte masks. Independent valid-read checks failed **511 of
512** primary masks on both original and revised bindings (`mask01`).
The spare passed. Both chip instances tie `stream_in_bwe_n` low.
The [subsequent correction](ASAP7_SRAM_MASKS.md) covers the raw byte-write interface.
These results do not validate masked writes through SECDED, SG13G2
hard macros, or a physical memory compiler.

### Proof boundary

The [SAT launcher](../synth/dc_fm_openroad/prove_sram_march.sh) compares
arrays from an arbitrary common initial image under a two-state model
with `async2sync`. A separate reference holds the complete 72-bit word
through a pause and computes the expected failure. Reset and one-step
preservation check all shared state and outputs with this replacement for
the defective sticky output. No clamp is excluded in those two proofs.
The additional reset/preservation pair checks the original failure bit
too, excluding only capture of a pending comparison in the legacy step.
A flat word-level attempt was stopped for cost. Bit-level mapping before
SAT finished all four checks in 7.37 CPU seconds.

The cross-tool run uses the **same** mapped file as OpenSTA. A preliminary
generic mapping produced a different netlist and the first matches were
incomplete. Yosys recoded the 3-bit FSM to seven one-hot flops.
[Pair generation](../synth/dc_fm_openroad/sram_fm_pairs.py) checks gate and
RTL outputs over 763 VCS cycles, then pairs 729 registers by signature.
The output inverter distinguishes the done register from the identically
behaving terminal state. Formality reads the original RTL and uses the
cell matches and seven state correspondences. The traces set no input
assumptions in Formality. Some unused library UDP helper modules produce
import warnings. The sequential cells use the project's functional models.
A copy with the D input of `mem_reg[0][0]` tied low failed on exactly
that compare point using identical guidance (`mutant01`). Neither LEC
covers the entire SoC.

## Standalone timing

See the [repeatability audit](#mapping-repeatability) before comparing these two maps.

Yosys 0.53+81, OpenSTA 2.6.0 and predictive ASAP7 RVT. The clock is
1,200 ps, input and output delays 120 ps, input driver INVx1, output
load 5 fF. The design is unplaced with no wire RC. Slack is in ps.

| Launch | TT old | TT new | SS old | SS new |
|---|---:|---:|---:|---:|
| Worst, MBIST enable | −883.7884 | +64.4651 | −2065.0383 | −477.0189 |
| Chip enable | +723.8037 | +400.1834 | +533.4564 | +42.5999 |
| Write enable | +705.4915 | +391.4773 | +518.2239 | +23.8798 |
| Address | −580.4278 | +633.3963 | −1580.3234 | +392.1262 |
| Repair address | −551.7035 | +653.3423 | −1534.5458 | +422.4074 |
| Write data | +957.4367 | +972.9763 | +897.3539 | +913.1169 |

Mapped area changed from 491.98752 to 453.56922 µm² (−7.81%). This
includes both the decode change and the two new state bits. **SS setup
still fails.** Chip and write enables lost margin. No hold, placement,
routing or electrical closure follows from this comparison.

## Replay

Use the [WSL setup](WSL_RECOVERY.md#environment-and-replay), choose a
single available CPU via `OR_CPUS` and supply the predictive PDK tree.
The probe reads the original RTL using Git. The LEC runner verifies
input and netlist hashes before and after the proof.

```bash
set -euo pipefail
flow=synth/dc_fm_openroad
run=$(mktemp -d "$GROQ_RUNS/march.XXXXXXXX")
bash "$flow/run_sram_march_probe.sh" "$run/probe"
bash "$flow/run_sram_march_depth.sh" "$run/depth"
bash "$flow/prove_sram_march.sh" "$run/eq"
bash "$flow/run_mxm_ctrl_lec.sh" "$run/dc" groq_sram_macro_sp
bash "$flow/run_sram_march_lec.sh" "$run/probe" "$run/lec"
bash "$flow/run_step0.sh" "$run/chip"
taskset -c "$OR_CPUS" python3 -B uvm_tb/vcs/run.py --out "$run/orig" --jobs 1 prog_cluster
taskset -c "$OR_CPUS" python3 -B uvm_tb/vcs/run.py --out "$run/int8" --jobs 1 --mxm-int8-only prog_cluster
python3 -B "$flow/check_mxm_programs.py" "$run/orig/prog_cluster" "$run/int8/prog_cluster"
```

## Full-chip comparison before placement

The reduced `groq_lpu_chip_top` now maps to **768,238** standard cells
plus 647 Yosys scope markers. This removes 5,011 cells relative to
`164467d` with IMEM predecode. The timing input set is unchanged.
Every RTL file for the candidate was checked against `c0a1398`.
Both designs use a single superlane with inferred FF storage, ten
predictive ASAP7 RVT Liberty files, ideal 1,200 ps core and 2,400 ps
host clocks. No memory timing view was used in this top-level run.

The seven setup searches use the same [comparison method](IMEM_PREDECODE.md#full-chip-comparison-before-placement).
Slack and changes are in ps. Each search still fails in both corners.

| Directed search | TT old | TT new | Δ TT | SS old | SS new | Δ SS |
|---|---:|---:|---:|---:|---:|---:|
| PC101 → APB | -420.7726 | -419.9034 | +0.8692 | -1253.2489 | -1251.8354 | +1.4135 |
| Any MXM PC → APB | -420.7726 | -419.9034 | +0.8692 | -1253.2489 | -1251.8354 | +1.4135 |
| Any launch → APB | -420.7726 | -419.9034 | +0.8692 | -1253.2489 | -1251.8354 | +1.4135 |
| MBIST launch | -10633.5049 | -7576.4116 | +3057.0933 | -9596.9121 | -6126.8218 | +3470.0903 |
| Through ICU enable | -9196.4141 | -7611.6323 | +1584.7818 | -7049.6865 | -5981.3877 | +1068.2988 |
| Into registered product | -78037.7734 | -78037.7734 | +0.0000 | -37199.9922 | -37199.9922 | +0.0000 |
| From registered product | -94.4796 | -104.6107 | -10.1311 | -763.5652 | -773.9675 | -10.4023 |

In the SS MBIST path the first inverter now contributes 2,036.0582 ps,
down from 3,910.6824 ps. The following OA21 contributes 577.4750 ps,
down from 1,073.5288 ps. These cells are still heavily loaded. PC101
remains the worst PC for APB data bit 29. PC98 still drives three input
pins directly and the peak across 128 named positive PC nets remains
six. The 64 row enables and 280 fanout anchors survived mapping. The
direct activation fan-in count at the APB outputs is zero in both MXMs.

Yosys cell area changed from 102,943.27098 to 102,486.29004 µm².
After literal ties, OpenROAD reports 107,972.4524 to 107,521.1140 µm².
The product input search is unchanged. Its extreme extrapolation under
unbuffered loads needs physical fanout repair before making frequency
estimates. Reduction slack degraded slightly at both corners. There is
no post-placement, hold, electrical or routing result for this revision.

Mapping ran on CPU 16 for 18 min 44 s, with peak RSS 4,699,272 KiB.
Single-thread OpenROAD used CPU 16 for 1 min 46 s and peaked at
3,676,792 KiB. Compare `imem01/sta` to `sram01/sta` under the same
recovery root. The inputs and netlist hashes are in
[`chip_sram_march_mapped_comparison`](../synth/dc_fm_openroad/ppa_measured.json).
To reproduce, use the [mapping and STA commands](MXM_ZERO_TELEMETRY.md#reproducing-the-measurements)
on separate source trees at `164467d` and `c0a1398` and run
`chip_imem_loads.py` on each mapped Verilog file.

## Mapping repeatability

**The standalone TT and SS changes above describe one pair of maps.**
Repeating the same 8×72 synthesis produced two netlists for each design.
The previous claim of a consistent area or timing improvement does not
hold across the observed maps. Both candidate maps still fail SS.

| Design | Pre-ABC RTLIL hash prefix | Mapped hash prefix | Area (µm²) | TT (ps) | SS (ps) |
|---|---|---|---:|---:|---:|
| Before March change | `db036ee71486` | `e2d075516730` | 491.98752 | −883.7884 | −2065.0383 |
| Before March change | `ef8a94362e98` | `d74563fb9b91` | 441.29286 | +279.9632 | −122.0983 |
| Revised | `d0a76ad3c56d` | `a45deebfcc47` | 453.56922 | +64.4651 | −477.0189 |
| Revised | `d42b9f05eb8a` | `12418cc111fe` | 451.80504 | +241.5719 | −214.8812 |

In `mask01/relative01` the SS change was +1588.0194 ps. In
`mask01/relative_new_directory_02` the SS change was −92.7829 ps.
The reference file was byte-identical. The candidate contained the
[ASAP7 mask fix](ASAP7_SRAM_MASKS.md) behind conditional compilation.
The synthesized inferred-storage source matches `c0a1398` after
preprocessing and removing blank lines. The old and new candidate
netlist hashes both occurred before and after the mask change.

Six further alternating runs per design (`mask01/ordering`) observed
one pair of hashes. Three probe repetitions with explicit
`read_slang --threads 1` still produced both baseline maps. Internal
March net numbering already differed in the optimization log. The
saved RTLIL graphs differ before ABC. The precise cause of the ordering
variation is unresolved. The probe now saves `before.il` and checks both
digests. Reproduce on fresh paths and compare the hashes before attributing
an observed change to RTL. Both revised maps independently passed
Formality with 814 points. The whole-chip results above are single
measurements for the recorded map hashes. Their variation has not been
sampled.
