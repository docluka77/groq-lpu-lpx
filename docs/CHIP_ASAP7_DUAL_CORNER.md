# Pipelined LPX top level on predictive ASAP7

The [nine-pin DOT candidate](CHIP_DOT_LOADS.md) measures the `4ab2e8c`
pre-placement map at 1200 ps. Its TT/SS setup WNS remains negative. All
global-route measurements below belong to earlier builds.

The [new buffer-tree comparison](CHIP_FANOUT.md) uses the unplaced FF map and separate reset checks. The global-route results below retain their original netlists and constraints.

The [March retention comparison](SRAM_MARCH_RETENTION.md#full-chip-comparison-before-placement) uses the `c0a1398` reduced FF-storage map. All seven unplaced setup searches still fail at both corners.

The [eight-entry IMEM comparison](IMEM_PREDECODE.md#full-chip-comparison-before-placement) measures the next RTL change before placement. Its SS MXM PC to APB slack is −1,253.2489 ps at `164467d`.

For the latest global route on the earlier RTL, see [PC and activation fanout](#pc-and-activation-fanout). The [new telemetry comparison](MXM_ZERO_TELEMETRY.md#full-chip-comparison-before-placement) uses unplaced maps. Its directed setup results have a different scope from the routed WNS below.

The full `groq_lpu_chip_top` in run `chip02` completed placement, two-clock CTS
and global routing on rgsver (node02, 2026-12-23). **Timing and electrical
checks fail.** Global routing estimates wire RC. This run provides no detailed
route, extracted SPEF, foundry DRC/LVS, silicon measurements or chip-level LEC.

## Configuration and provenance

* The `fullchip` preset exercises all four LPX engines, the N+10 sampler,
  AXIS CDC and a pipelined VXM. One superlane, four banks, three address
  bits, eight instruction slots and INT8 MXMs are enabled. This small-memory
  configuration uses synthesized storage. The separate 16-macro memory
  result does not apply to this die.
* Yosys 0.53+81 with slang, the explicit ASAP7 DFF map and ABC produced
  776,452 cells. The completed mapping from `chip01` was reused byte for
  byte after correcting the container path to the tie-cell helper.
  Mapping SHA-256 is
  `1975ac60d7411ed60a25c69dd98a1f761bfb965e2dab32f5c55ecf77f55ff23b`.
  The physical run used OpenROAD v2.0-17598-ga008522d8, CPU 45, one thread,
  a 19 GiB container limit, no GPU and target utilization 0.45.
* The physical flow supplied 64,105 TIEHI and 51,476 TIELO cells before
  placement. The 494.1 × 494.1 µm floorplan has 128,130 µm² of reported
  design area after global routing. CTS covered all 78,145 core and 1,066
  host sinks with 12,689 and 197 inserted clock buffers respectively.
* The propagated core clock has a 1,200 ps period. The asynchronous AXIS
  host clock has a 2,400 ps period. The 148 AXIS inputs and tready now use
  240 ps host IO delays so the asynchronous clock groups leave them timed.
  Other timed IO uses 120 ps core delays. The external reset and scan-mode
  exceptions are unchanged. The timing check retains internal recovery
  and removal paths.

## Global routing and timing

OpenROAD routed 941,285 nets with 9,383,558 µm total wirelength and 0/0/0
overflow. TT vectorless power was 290.999 mW including 91.8564 µW leakage,
with 0.15 activity and 0.5 duty. The limits report lists 5,710 max slew
and seven max capacitance violations. Of 40 endpoints flagged by
`check_setup`, 37 D pins and three outputs connect directly to physical
tie cells in the written netlist. The checker records each unresolved name
if this tracing fails. The flow adds no exceptions to suppress these warnings.

| Corner | Path group | Worst max (ps) | Worst min (ps) |
|---|---|---:|---:|
| TT 0.70 V 25 °C | core | −3145.2529 | −503.5910 |
| TT | host_clk | +1234.7749 | +49.0496 |
| TT | asynchronous recovery / removal | −1959.6418 | +72.6769 |
| SS 0.63 V 100 °C | core | −4608.7925 | −729.3210 |
| SS | host_clk | +1010.9168 | +67.9536 |
| SS | asynchronous recovery / removal | −2860.3435 | +109.5145 |

The combined setup TNS was −149,897,008 ps. The nonpositive-slack search
returned 89,739 max and 2,902 min paths at TT, 113,896 max and 2,903 min
at SS. The search limit is 100,000 per path group, including asynchronous
checks. These are path counts and can exceed the number of flops.

Both corners' 100 worst max paths start at `_1409201_/QN`, the register
driving `csr_mbist_en` (CTRL bit 5). The worst path crosses halt and
instruction selection into the east MXM and ends at `_0985250_/D`.
The SS recovery failure starts at `_1405933_` in the internal reset path.
Of 100 worst SS min paths, 99 start at sampler tree inputs. The worst
runs from `spec_tree_parent_i[10]` to `_0799681_/D`.

The historical top at the same clock periods had core max slacks of
−5340.6694 ps TT and −8571.7646 ps SS. The critical path moved away from
the old logits logic. The host IO constraints and physical constant
drivers also changed, so this comparison cannot isolate the sampler effect.
[Standalone sampler closure](SAMPLER_PIPELINE.md) applies only to that block.

## Reproduction and acceptance

Use a new output directory with the site tool environment, prepared ASAP7
views and an allocated CPU. Set `OR_CPUS` to the allowed logical CPU.

```bash
flow=synth/dc_fm_openroad
out="$GROQ_RUNS/chip-new"
OR_THREADS=1 OR_CHIP_MEMORY=19g bash "$flow/run_asap7_7nm_signoff.sh" "$out" fullchip
chip="$out/chip_top_v2_lpx_7nm"
python3 -B "$flow/check_chip_grt.py" "$chip/openroad.log" "$chip/global.sdc"
```

The launcher records `metrics.json` and `timing.rc` in the chip directory.
A successful flow exit only means the tools finished. Gate code 2 records
open timing, coverage, routing or electrical checks. A missing or malformed
timing report is an error. Check `timing.rc` or invoke the checker directly
for a blocking gate. The measured run completed with flow code 0 and gate
code 2. The checker was replayed on the saved log, SDC, coverage, netlist
and limits report. The measured data live under `chip_asap7_grt_pipeline`
in [ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json).

## Reset tree experiment

Run `chip_reset01` reused the `chip02` post-CTS database, targeting
the core reset path without changing its combinational driver, RTL, clock
trees or constraints. Both runs use the same mapped chip. OpenROAD ran on
CPU 46 with one thread and an 18 GiB container limit. This experiment is
independent of the automatic hold repair on CPU 45.

The original `core_rst_n` network used 1,770 non-inverting buffers with
depths from zero to 46. The new network groups loads by position in
quadrants with 15 or 16 loads per leaf and 5,461 buffers over seven levels.
Both traversals reached the same 61,589 RESETN, 111 SETN, 2,319 A and four B
pins by name. Detailed placement moved cells at most 1.3 µm.
The SDC matched byte for byte after the four-line timestamp header.
An independent comparison of the exported Verilog traced the two reset trees,
removed their non-inverting buffers and wire declarations and compared all
1,796,727 remaining statements after normalizing the reset net names.
This structural check complements the block proofs. Full-chip Formality
equivalence remains unverified.

| Group | TT max (ps) | TT min (ps) | SS max (ps) | SS min (ps) |
|---|---:|---:|---:|---:|
| Recovery / removal | +454.5453 | +72.8653 | +243.0867 | +109.8028 |
| Host | +1220.3088 | +49.0492 | +1005.6140 | +67.9536 |
| Core | −3087.3496 | −534.2627 | −4550.9785 | −763.6224 |

Recovery and removal pass in both corners. Setup TNS changed to
−91,888,312 ps. The SS core min slack regressed by 34.3014 ps.
Of the 2,904 nonpositive SS min paths, all start at primary inputs,
and 1,168 end at pins that also have setup violations. TT has 2,902
input min paths and five register min paths. Setup remains dominated by
`_1409201_/QN` with 33,518 of the 62,137 nonpositive SS max paths.

Global routing covered 944,976 nets with zero overflow and 9,322,298 µm
wirelength. Design area was 128,351 µm² and TT vectorless power was
290.833 mW. The aggregate limits report has 5,746 max slew and six max
capacitance violations. The four long reset trunks exceed the 320 ps transition
limit, so positive recovery alone is insufficient to accept the tree.
This experiment is opt-in. The reference fullchip flow remains unchanged.

```bash
tree="$GROQ_RUNS/chip-reset-new"
bash "$flow/run_asap7_chip_eco.sh" reset "$chip" "$tree"
python3 -B "$flow/check_reset_tree.py" "$chip/routed_netlist.v" "$tree/routed_netlist.v"
cat "$tree/timing.rc"
```

The reset experiment checks the root cell, buffer count, depth and fanout
of this mapped design before making changes. A different mapping needs a
fresh inspection. The separate `repair` and `route` modes run a generic
post-CTS hold repair and route its saved database, respectively. The table
above reports only the reset experiment. The complete metrics are under
`chip_asap7_grt_reset_tree` in the PPA data.

## Hold closure with the balanced reset tree

Run `chip_delay02` on rgsver (node02, 2026-12-23) meets both corners'
minimum-delay checks with zero global routing overflow. **Setup and
electrical checks remain open.** This is a single-superlane fullchip
experiment with the same 1,200/2,400 ps clocks and IO delays as `chip02`.

| Global route | TT setup / hold (ps) | SS setup / hold (ps) | TT / SS nonpositive min paths | Overflow |
|---|---:|---:|---:|---:|
| chip02 | −3145.2529 / −503.5910 | −4608.7925 / −729.3210 | 2,902 / 2,903 | 0/0/0 |
| chip_reset01 | −3087.3496 / −534.2627 | −4550.9785 / −763.6224 | 2,907 / 2,904 | 0/0/0 |
| chip_delay01 | −3109.1187 / −394.0043 | −4571.7842 / −561.9222 | 1,597 / 1,602 | 3/3/36 |
| chip_delay02 | −3122.2021 / +6.0097 | −4583.9307 / +17.5156 | 0 / 0 | 0/0/0 |

The independent automatic hold control on CPU 45 used a 14 GiB limit.
Its placement-estimated worst hold stayed at −498.027 ps from iteration
10 through the last logged iteration (230). The control was stopped to
release resources. Its exit code 137 followed the explicit container stop.
No routed result is attributed to that control.

Both delay experiments used CPU 46, one OpenROAD thread, 17 GiB container
limits and no GPU. They started from the saved reset-tree placement.
The first version inserted 25,508 buffers. All remaining SS min paths
originated at inputs outside the first port set. The revised run covers
1,305 live input ports and six individual D pins, including the fast
branch of `kv_in_hi_i[9]`. It uses **38,537 new buffers** including eight
on the four reset trunks. A 10 µm placement grid limits additional load
to 94 buffers per tile before legalization and estimates existing cell
occupancy. The planning limit applies before detailed placement. Maximum
displacement fell from 29.6 to 3.2 µm.

* The exported SDC matches the original `chip02` post-CTS SDC after
  excluding the timestamp header. The same 40 physically tied endpoints
  appear in all three checked netlists. All timing groups remain visible.
* The chip export matches all 1,807,649 statements from `chip_reset01`
  after collapsing the 38,537 named non-inverting buffers and their wires.
  The comparator rejects cycles, dangling branches, unexpected cell counts
  and changes in other statements. This is a structural comparison.
* TT recovery/removal is +568.0263/+74.4022 ps and SS +378.5327/+112.2311 ps.
  Host setup/hold is +1248.1998/+49.0492 ps TT and +1025.8733/+68.0623 ps SS.
  The min search through 40 ps still contains 413 TT and 27 SS paths.
  Both worst min paths end at `_0801815_/D` in the sampler pipeline.
  FF, variation and extracted RC could change those small margins.
* The route covers 983,513 nets with 9,452,522 µm wirelength and 131,258 µm²
  design area. TT vectorless power is 294.717 mW including 94.6892 µW leakage.
  Relative to the reset-only route the cost is 2,907 µm² and 3.884 mW.
* No reset-tree slew violation remains. Aggregate violations include 5,647
  max slew and six max capacitance checks. Three slew failures are on the
  first delay cells at `spec_logits_i[91]`, `spec_logits_i[9]` and
  `spec_token_ids_i[31]`. Separate TT and SS limits reports contain
  4,424/6 and 5,294/6 slew/capacitance violations. The aggregate report
  includes overlapping pins across corners.

### Remaining setup path

The setup tradeoff against the reset-only route is 47 additional
nonpositive TT paths and 225 additional SS paths. SS worst setup regresses
by 32.9522 ps. Combined setup TNS is −93,471,904 ps. Of 62,362 SS max
paths, 33,523 start at `_1409201_/QN` on the MBIST control path and 616
start at primary inputs. On the worst SS path, the east MXM column 12,
row 15 multiplier B[0] arrives at 4769.6235 ps (`_0974754_/Y`).
The stage register D pin arrives at 6557.4697 ps against a requirement
of 1973.5389 ps. The downstream arithmetic and gating alone consume
1787.8462 ps on this path. The next RTL work must address both the
control and operand selection before the multiplier and the product
reduction before the existing first-stage register. Any new pipeline
latency needs corresponding instruction scheduling and functional checks.

### Replaying the measured delay experiment

```bash
delay="$GROQ_RUNS/chip-delay-new"
OR_CHIP_MEMORY=17g bash "$flow/run_asap7_chip_eco.sh" delay "$tree" "$delay"
cat "$delay/timing.rc"
python3 -B "$flow/check_chip_grt.py" "$delay/openroad.log" "$delay/global.sdc"
```

The runner checks the exact reset database and both input reports by
SHA-256. A changed physical database or report requires recalibration.
It compares the SDC and runs the structural checker on the exported
netlist. The replayed gate gives `min_delay_pass=true`, `grt_timing_pass=false`,
`grt_electrical_pass=false` and code 2. The archived PPA entry is
`chip_asap7_grt_hold`. The default fullchip preset still emits a fresh
baseline before either physical experiment.

## Retimed INT8 top and upper metal

The [two-cycle MXM and dispatch change](MXM_CTRL_RETIME.md) from
`f86ced8` was measured on rgsver (node02) on 2026-12-23. Configuration
is still the one-superlane `fullchip` preset with small synthesized
memories. The comparison below holds synthesis, placement, clock trees,
timing constraints, IO assumptions and the 25% routing adjustment fixed.
Both corners use propagated clocks. Numbers are in ps.

The first placement attempt after the RTL change diverged (GPL-0307).
`OR_STABLE_GPL=1` limits the Nesterov coefficient to 1.03 and uses one
virtual reweight at 45% overflow. It defers physical resizing until
placement converges. Final density overflow was 0.099765. The repaired
design has 85,698 core and 1,066 host sinks. Yosys 0.53+81 mapped
779,215 cells before physical insertion. The identical mapping was
reused after the failed trial. Both global routes use OpenROAD
v2.0-17598-ga008522d8 on CPU 45 with one thread and a 21 GiB limit.

| Signal layers | Clock layers | Max H / V / total overflow | Wire µm | TT power mW | Slew / cap failures |
|---|---|---:|---:|---:|---:|
| M2–M7 | M4–M7 | 12 / 5 / 2,088 | 9,222,871 | 296.471 | 9,783 / 11 |
| M2–M9 | M4–M9 | 0 / 0 / 0 | 8,860,045 | 293.977 | 5,855 / 6 |

Both routes have 937,805 nets, 128,121 µm² design area on a 499.5 µm
square die, byte-identical gate exports and the same SDC after excluding
the four-line header. The 40 coverage exceptions trace to constant
drivers. The original M2–M7 route had TT/SS setup −3411.5737/−4771.7104
and hold −536.6669/−772.3838. The original SS worst path starts at
`pc_sl[96]` and passes through MXM east zero telemetry to CSR read data.
Upper metal moves the worst launch to `pc_sl[66]` and retains the
`csr_prdata_o[29]` endpoint.

### M2–M9 before reset and delay repair

| Corner | Core setup / hold | Host setup / hold | Recovery / removal | Nonpositive max / min |
|---|---:|---:|---:|---:|
| TT | -2677.0164 / -447.9687 | +1464.1837 / +43.9505 | -1335.7129 / +85.2309 | 88,425 / 2,909 |
| SS | -3971.0796 / -671.3325 | +1054.7389 / +63.6149 | -2164.7437 / +139.0172 | 117,196 / 2,911 |

The nonpositive counts include all path groups, with a separate search
limit of 100,000 per group. Both raw runs return gate code 2. SS recovery
fails on the unbalanced reset. The PPA archive entry `mxm_ctrl_asap7_grt`
includes both runs. Power uses vectorless activity. Global-route
parasitics and the predictive PDK limit these estimates to this flow.
The `6616bd0` hold result above used two physical ECOs and M2–M7.

```bash
flow=synth/dc_fm_openroad
export OR_THREADS=1 OR_CHIP_MEMORY=21g OR_STABLE_GPL=1
# Set OR_CPUS to one available CPU. Use a new run directory each time.
out="$GROQ_RUNS/mxm-physical-new"
bash "$flow/run_asap7_7nm_signoff.sh" "$out/grt" fullchip
base="$out/grt/chip_top_v2_lpx_7nm"
upper="$out/m9"
bash "$flow/run_asap7_chip_eco.sh" m9route "$base" "$upper"
cat "$upper/timing.rc" "$upper/metrics.json"
```

## Seven-level reset tree for the retimed top

Run `reset01/route` on rgsver rebuilt only the non-inverting reset tree
from the M2–M9 post-CTS checkpoint above. The launcher finds the AO21
driver and extracts a fresh signature from the reference gate export.
The database traversal verified every one of 62,950 sinks before and
after replacing 1,738 buffers (up to 47 levels) with 5,461 buffers in
seven levels. Removing both trees gives 1,790,608 matching statements.
The SDC matches the original post-CTS constraints after its header.
These checks cover structural preservation of the ECO.

The full M2–M9 reroute has zero overflow, 941,528 nets, 8,924,074 µm
wirelength, 128,355 µm² design area and 294.423 mW vectorless TT power.
Recovery and removal pass. The combined TNS is −111,622,992 ps.
There are 5,603 slew and six capacitance violations. Gate code is 2.

| Corner | Core setup / hold | Host setup / hold | Recovery / removal | Nonpositive max / min |
|---|---:|---:|---:|---:|
| TT | -2653.0742 / -448.7161 | +1462.0942 / +43.9505 | +563.7227 / +85.2309 | 54,848 / 2,910 |
| SS | -3971.6191 / -672.1664 | +1055.0967 / +63.6149 | +369.8239 / +139.0778 | 69,839 / 2,911 |

### Directed setup checks in ps

| Scope | TT | SS | SS start → end |
|---|---:|---:|---|
| From MBIST register | −809.6072 | −1678.2020 | `_1414820_` → `_0913992_` |
| Through effective ICU enable | −2250.9456 | −3636.2229 | `_1417303_` → `_0913992_` |
| To signed product registers | −1928.9430 | −2871.6455 | `_0902161_` → `_1189155_` |
| From product registers | −402.3633 | −1110.8401 | `_1208391_` → `_1109794_` |

The mapping check locates all 8,192 product bits by direction, column,
row and bit index and confirms the timing endpoints after routing.
The SS product capture ends at west column 6, row 15, bit 14, starting at
`pc_sl[66]`. The worst reduction starts at west column 9, row 12, bit 3.
Every product capture endpoint violates setup in both corners. In the
unrestricted SS summary, 735 worst paths launch from product registers
and zero from MBIST. The directed MBIST query still fails by 1678.2020 ps.
The ICU and MBIST searches share an endpoint here. The summary keeps
only a worst path per endpoint and cannot establish closure of a cone.

Reproduce with the same environment and `upper` directory as above.

```bash
tree="$out/mxreset"
bash "$flow/run_asap7_chip_eco.sh" mxreset "$upper" "$tree"
cat "$tree/structural.log" "$tree/metrics.json" "$tree/mxm_paths.json"
```

The archive entry is `mxm_ctrl_asap7_reset`. The last diagnostic
temporarily tightens max transition to 260 ps to select near-limit nets.
It runs after production STA, exported constraints and checkpoint writes.
The official limit stays at 320 ps.

## Retimed chip hold and electrical closure

On rgsver (node02, 2026-12-23) the `mxfix` and `mxtrim` passes
legalized and globally rerouted the complete retimed preset on M2–M9.
OpenROAD v2.0-17598-ga008522d8 used one thread on CPU 45, 21 GiB maximum
per container, no GPU. Both runs used the same dual-corner libraries
and propagated SDC as the post-CTS checkpoint. There are 40 constant
endpoints and no unresolved coverage items.

| Checkpoint | TT setup / hold (ps) | SS setup / hold (ps) | Slew / cap | Overflow H / V / total |
|---|---:|---:|---:|---:|
| Seven-level reset | −2653.0742 / −448.7161 | −3971.6191 / −672.1664 | 5,603 / 6 | 0 / 0 / 0 |
| `fix01` | −2596.7957 / +20.2223 | −3937.5779 / −0.1830 | 98 / 0 | 0 / 0 / 0 |
| `trim01` | −2631.1677 / +24.6088 | −3965.5110 / +39.6060 | 0 / 0 | 0 / 0 / 0 |

The first pass placed 36,264 delay buffers on 1,305 inputs. It used the
worst and alternate min paths, fallback delay counts on unseen live bus
bits and a tile occupancy limit. It also added eight reset trunk buffers
and 7,270 drive buffers. The remaining SS hold failure launched from
`dot_wt_stream_i[3]`. The second pass inserted three delay stages only
at `_0780164_/D`. The 98 slew failures were on seven networks. Including
near-limit internal nets above a 275 ps diagnostic guard, 53 networks
received 213 drive buffers. No production constraint was relaxed.

Collapsing all 43,758 inserted non-inverting buffers directly against
the reset-only export reproduced 1,801,530 statements. The independent
incremental comparison returned the same SHA-256 digest. The production
320 ps slew check and max-capacitance check each returned zero violations
in both individual corner reports and the aggregate report. The tighter
diagnostic measured a peak transition of 310.7541 ps.

### Final timing in ps

| Corner | Core setup / hold | Host setup / hold | Recovery / removal | Nonpositive max / min |
|---|---:|---:|---:|---:|
| TT | -2631.1677 / +24.6088 | +1465.7515 / +43.9505 | +559.2172 / +85.2309 | 51,534 / 0 |
| SS | -3965.5110 / +39.6060 | +1079.5830 / +63.6149 | +341.3741 / +139.3356 | 68,041 / 0 |

The two min paths in SS and 423 in TT at or below 40 ps are small
margins. The gate reports `min_delay_pass=true`,
`grt_electrical_pass=true`, **`grt_timing_pass=false`** and exit code 2.
The data cover two corners with estimated RC. They do not establish
fast-corner hold, variation-aware STA, detailed routing or signoff.

| Directed setup (ps) | TT | SS |
|---|---:|---:|
| MBIST launch | −771.3483 | −1566.9072 |
| Effective ICU enable | −2111.1367 | −3411.9829 |
| To registered products | −1905.9412 | −2891.5728 |
| From products into reduction and accumulation | −387.4214 | −1117.8260 |

The worst setup path in both corners now runs from `pc_sl[66]` to
`csr_prdata_o[27]` via west operand selection and the combinational
zero-count readback. In the SS worst-per-endpoint report, 43,666 of
68,041 rows launch from the eight PC buses, including 21,167 from
`pc_sl[17]`. There are 8,192 failing product capture endpoints and 790
rows launched by product registers. These classifications overlap.
The west column 6 row 15 product bit 14 arrives at 4829.7651 ps versus
1938.1923 ps required. The largest SS reduction violation launches from
west column 14 row 13 bit 3. Unrestricted MBIST launch count is zero,
while its separately constrained search remains negative.

The final route has 985,286 nets and 9,271,879 µm wirelength. Reported
design area is 132,933 µm², TT vectorless power 302.108 mW, leakage
96.0672 µW. Against `6616bd0`, TT and SS worst setup improve by
491.0344 and 618.4197 ps. Combined TNS worsens from −93,471,904 to
−104,467,424 ps and SS nonpositive max count rises from 62,362 to
68,041. The new register boundary, CTS, placement and upper metal all
changed. This comparison measures the complete configurations.

### Reproduction of both hold passes

Continue from the seven-level reset route using new output directories.

```bash
fixed="$out/mxfix"
trimmed="$out/mxtrim"
bash "$flow/run_asap7_chip_eco.sh" mxfix "$tree" "$fixed"
bash "$flow/run_asap7_chip_eco.sh" mxtrim "$fixed" "$trimmed"
cat "$trimmed/metrics.json" "$trimmed/mxm_paths.json" "$trimmed/timing.rc"
python3 -B "$flow/chip_pc_paths.py" "$base/groq_lpu_chip_top_mapped.v" "$trimmed"
python3 -B "$flow/check_chip_delay.py" "$tree/routed_netlist.v" "$trimmed/routed_netlist.v" 43758
```

The direct-check count applies to this checkpoint only. The runner
derives counts for each new route. The measured archive entry is
`mxm_ctrl_asap7_hold_electrical`.

## PC and activation fanout

The final selected `pcfix04/route` uses the same one-superlane
`groq_lpu_chip_top` configuration, clocks and predictive ASAP7 libraries
as the retimed chip above. It improves the worst setup slack and TNS
while retaining passing hold, slew and capacitance checks. **Core setup
still fails in both corners.** The archive key is
`mxm_ctrl_asap7_pc_fanout`.

### Physical changes and checks

* Starting from `trim01/route` at `b0e0a3e`, the new placement groups
  the loads of 24 low PC bits and 256 MXM activation bits by location.
  Each PC root drives separate direct and inverted branches. The source
  registers, clock network, combinational logic outside the unary trees
  and program latency are unchanged. The rebuilt cones use 11,708 buffer
  and inverter cells, up from 3,441.
* `chip_fanout.py` traces each sink back to its source and counts
  inversions modulo two. Both exports have 61,293 sinks, including
  8,372 with inverted polarity. Comparing normalized exports matched
  1,882,188 statements. The pre-route export also matched the routed
  Verilog byte for byte. After the drive repairs, an independent direct
  comparison collapsed 361 new buffers and reproduced all 1,905,580
  statements of the fanout reference. These are structural checks.
  The [RTL and technology mapping proofs](MXM_CTRL_RETIME.md) cover
  blocks. There is no top-level RTL-to-gates Formality result here.
* Each pass ran on rgsver (node02) on 2026-12-23 with OpenROAD
  v2.0-17598-ga008522d8 and one thread on CPU 45. Container limits were
  20 GiB through `pcfix03` and 25 GiB for `pcfix04`. The normal drive
  guard was 270 ps for the first repair and 310 ps for later repairs.
  All actual violations were included regardless of guard. The production
  max transition stayed at 320 ps. Each pass repeated detailed placement,
  global routing and RC estimation. The last run also made an extra
  electrical probe before collecting metrics. It found zero violations,
  so no incremental reroute was executed.

| Route | Extra drive buffers, cumulative | SS setup (ps) | SS hold (ps) | Slew / cap |
|---|---:|---:|---:|---:|
| `pc01` | 0 | −3686.0559 | +31.9329 | 69 / 0 |
| `pcfix01` | 304 | −3669.3870 | +39.6060 | 25 / 0 |
| `pcfix02` | 325 | −3690.6594 | +39.6060 | 3 / 0 |
| `pcfix03` | 339 | −3641.7830 | +32.0837 | 10 / 0 |
| `pcfix04` | 361 | −3702.1133 | +32.0837 | 0 / 0 |

The preceding trial had a better SS setup number but failed electrical
limits. All five routes had 0 / 0 / 0 overflow. The selected route has
993,914 routed nets, 9,828,351 µm wirelength and 135,284 µm² design
area. TT vectorless power is 308.158 mW including 99.7463 µW leakage.
Relative to `trim01` the extra area is 2,351 µm² and power is 6.050 mW.

### Selected dual-corner timing in ps

| Corner | Core setup / hold | Host setup / hold | Recovery / removal | Nonpositive max / min |
|---|---:|---:|---:|---:|
| TT | -2306.9355 / +24.6089 | +1465.5361 / +43.9505 | +568.0192 / +85.2309 | 51,534 / 0 |
| SS | -3702.1133 / +32.0837 | +1076.3021 / +63.6148 | +351.7802 / +139.3356 | 68,451 / 0 |

The SDC matches post-CTS after the four-line timestamp header. The
coverage report still has 40 tied endpoints and zero unresolved items.
The independent TT and SS limits reports and aggregate limits report
have zero max-slew and max-capacitance failures. Peak diagnostic slew
is 310.6842 ps. There are 419 TT and seven SS min paths at or below 40 ps.
The combined TNS is −92,875,504 ps. The timing gate returns 2 with
`min_delay_pass=true`, `grt_electrical_pass=true` and
`grt_timing_pass=false`. The host and reset checks pass.

| Setup scope (ps) | TT | SS | SS start → end |
|---|---:|---:|---|
| MBIST launch | −807.9741 | −1608.8313 | `_1414820_` → `_0913915_` |
| Through effective ICU enable | −2130.1816 | −3435.5125 | `_1417303_` → `_0913915_` |
| To products | −1048.4551 | −1911.5984 | `_0902196_` → `_1056940_` |
| From products | −389.5465 | −1110.8674 | `_1208391_` → `_1109794_` |

Against `trim01`, the SS worst product capture improves by 979.9744 ps.
The reduction improves by 6.9586 ps. The SS MBIST and ICU scopes worsen
by 41.9241 and 23.5296 ps. PC launch rows in the SS endpoint summary
fall from 43,666 to 16,215. All 8,192 product endpoints still fail in
SS (8,125 in TT). Of the SS rows, 787 launch from product registers.
No MBIST launch wins in the unrestricted summary, but the targeted
search shows a real violation. Counts for different scopes overlap.

The worst core path now starts at `pc_sl[101]` in the high-bit address
range check and passes through east operand selection,
`mxm_e_act_data[12]` and zero counting to `REG_VXM_TELEM`. It ends at
`csr_prdata_o[27]` in TT and bit 25 in SS. The SS product path launches
from the same PC bit to east column 5, row 2, product bit 14. Its data
arrives at 3854.7251 ps versus 1943.1266 ps required. The SS reduction
launches from west column 9, row 12, product bit 3. Its endpoint sees
3035.8186 ps versus 1924.9510 ps required. An extra reduction stage alone
would leave both address-to-operand and telemetry paths open. Any new
cycle boundary at issue or commit needs an explicit PC, stall, write
collision, telemetry and VLIW scheduling contract.

Compared with `6616bd0`, worst TT and SS setup improve by 815.2666
and 881.8174 ps respectively and TNS improves by 596,400 ps. The
nonpositive TT/SS max counts grow from 44,895/62,362 to 51,534/68,451.
Area and TT power increase by 4,026 µm² and 13.441 mW. These changes
combine retiming, physical optimization and extra routing layers.
All measurements are global-route estimates. Detailed routing, extracted
parasitics, FF/variation and foundry signoff remain open.

### Replaying the selected fanout route

Use the `base`, `trimmed`, `out` and `flow` variables defined above
with the retimed mapped netlist and a fresh output tree.

```bash
mapped="$base/groq_lpu_chip_top_mapped.v"
fan="$out/pc01"
export OR_CHIP_MEMORY=20g
bash "$flow/run_asap7_chip_eco.sh" fanout "$trimmed" "$fan" "$mapped"
previous="$fan"
for pass in 01 02 03 04; do
    if [ "$pass" = 04 ]; then export OR_CHIP_MEMORY=25g; fi
    next="$out/pcfix$pass"
    bash "$flow/run_asap7_chip_eco.sh" fantrim "$previous" "$next" "$mapped"
    previous="$next"
    if [ ! -s "$next/limits.rpt" ]; then break; fi
done
cat "$previous/metrics.json" "$previous/mxm_paths.json" "$previous/timing.rc"
python3 -B "$flow/check_chip_delay.py" "$fan/routed_netlist.v" "$previous/routed_netlist.v" 361 --spur
```

The final count of 361 is specific to the recorded route. Check the
cumulative count in `structural.log` on a different route.
