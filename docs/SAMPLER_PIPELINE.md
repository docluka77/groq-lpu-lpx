# Speculative sampler pipeline and multi-lane verification

## Interface contract

The chip-level default is `P_SPEC_PIPELINE=1`. A request accepted on rising
edge N retires on rising edge N+10. The interface accepts a request every
clock. Clients must use `spec_valid_o` to qualify the selected token, committed
tokens and KV advance. The CSR and PMU capture that result at the next edge.
A bubble keeps the last retired payload. Reset discards all inflight requests
and restores the RNG seed. Use `P_SPEC_PIPELINE=0` to retain the original
registered interface timing. The standalone `groq_spec_decode_tree_sampler`
remains the single-cycle oracle for differential simulation.

| Register stage | Sampling | Tree verification |
|---|---|---|
| 1–5 | Two bitonic layers each. Snapshot mode, thresholds, temperature and RNG on acceptance. | Verify local probabilities and extend valid paths to depth four. |
| 6–7 | Registered unsigned difference, scaled and clamped weight | Select using depth, probability and lowest-index tie break. |
| 8–10 | Four prefix levels, nucleus and mass, integer target | Append the bonus token and align the result with the request. |
| 11 | Select the first crossing and retire the selected mode, tokens, masks, KV advance and post-step RNG state together. | Same valid signal for all modes. |

## Reproduction on rgsver

Use a fresh checkout and the project's existing EDA environment. Set
`GROQ_SYN_ROOT` to the DC installation and `STORIES_MODEL` to the directory
with the two hash-checked Stories260K assets. Keep run directories outside Git.

```bash
export GROQ_SYN_ROOT="$(dirname "$(dirname "$(command -v dc_shell)")")"
bash synth/dc_fm_openroad/run_step0.sh "$GROQ_RUNS/step0"
bash synth/dc_fm_openroad/run_sampler.sh "$GROQ_RUNS/paired"
# Requires the prepared ASAP7 tree, PD_ROOT and the existing OpenROAD container.
OR_THREADS=1 bash synth/dc_fm_openroad/run_asap7_7nm_signoff.sh "$GROQ_RUNS/sampler_grt" sampler
```

`node02` ran Verilator 5.018 with raw `-Wall` for both CDC settings, VCS
X-2025.06-SP1 with UVM 1.2 for seeds 9501–9506 and the HTTP/SSE self-test.
All six UVM tests passed with zero UVM errors or fatals. The service generated
48 tokens in three requests with 12 SSE chunks. The suite used CPU 46,
one job and single-threaded numerical libraries. No GPU was requested.

Case 9504 checks that the result is neither early nor duplicated and exercises
the CSR update. Case 9506 broadcasts a value and then uses three one-hot DMA
masks. It checks all four corrected data words at slice 2, stream 0 after a
shared 144-bit instruction. The four-lane test covers the small behavioral
memory configuration. Physical SRAM arrays and multi-layer generation are
separate verification targets.

The droop controller uses the union of active slices and the smallest
combined skip count across lanes. Its scale remains normalized to one lane.
The zero-skip CSR still reads lane 0. Neither value measures full-die current.

## Matched DC experiment and RTL equivalence

The complete `paired02` run on rgsver (node02, CPU 46, no GPU) used
DC X-2025.06-SP4, `class.db`, the same 120 ns period for both designs and
the existing fast mapping option with design-rule optimization disabled.
This comparison measures the logic tradeoff in the teaching library.

| DC metric | Single-cycle oracle | N+10 pipeline |
|---|---:|---:|
| Cells reported by DC | 34,869 | 29,740 |
| Area in library units | 64,393 | 100,551 |
| Critical arrival (ns) | 242.36 | 84.94 |
| Setup slack (ns) | −123.21 | +34.26 |
| Setup TNS (ns) | −4,291.19 | 0 |
| Violating setup paths | 83 | 0 |

Formality X-2025.06 compared the pipeline RTL to its native DC netlist
with the matching SVF. **7,204 points passed**, comprising 381 outputs
and 6,823 registers. No failing or unmatched compare points were reported.
The SVF report accepted all 834 constant-register and 24 multiplier commands.
It rejected 70 of 307 uniquify commands (1,699 accepted out of 1,769 total).
There were also 2,993 unread reference points. The 117 implementation
nets flagged by FM-399 were traced to 87 omitted DesignWare carry outputs,
22 unconnected sum bits and eight unconnected product bits. No functional
output was excluded. The proof covers the revised RTL and its DC implementation.
The separate ASAP7 proof compares mapped and routed gates.

An earlier paired run timed out in legacy DC. A diagnostic comparison
without guidance failed on seven bits of weight zero and had 834 unmatched
reference points. The native SVF resolves the constant optimizations.
An earlier worker could not connect back because the node name resolved
to a nonlocal IP. On an affected node only, set `GROQ_FM_LOCAL_IPV4` to
a verified local IPv4 address. The optional wrapper uses the installed
`bwrap` to project a hostname mapping only into the child process tree.
The host resolver, tool installations and license settings stay unchanged.

```bash
flow=synth/dc_fm_openroad
# Set OR_CPUS to one allocated logical CPU and GROQ_SYN_ROOT to the DC root.
bash "$flow/run_sampler.sh" "$GROQ_RUNS/paired-new"
# To repeat only Formality against those exact DC outputs
bash "$flow/run_sampler_lec.sh" "$GROQ_RUNS/paired-new/groq_spec_sampler_pipe/dc" "$GROQ_RUNS/lec-new"
```

`SAMPLER_PIPE_ONLY=1` skips the legacy DC baseline while retaining the
differential simulations. The complete paired run and the standalone
rerun in `lec02/result` both verified 7,204 points. The archived paired
reports are under `paired02/results/groq_spec_sampler_pipe/{dc,lec}`.

## Sampler SS closure at 1200 ps

On node02 the original pipelined checkpoint had 140 negative SS setup
endpoints and 227 negative SS hold endpoints. The first physical repair
eliminated the hold failures but left 116 setup failures. The revised RTL
registers the sorted byte difference before multiplying by inverse temperature.
It selects the unique crossing of the cumulative sum and the draw in parallel.
All weights are positive and the draw is strictly below the selected mass.
The change preserves N+10 retirement, bubble behavior and request throughput.

All three differential VCS X-2025.06-SP1 seeds (9504, 77121, 17) passed
20,012 checks each on the revised RTL. The standalone Verilator 5.018
`--lint-only -Wall` check passed. VCS, Yosys 0.53+81 with slang and ABC,
and OpenROAD v2.0-17598-ga008522d8 ran serially on CPU 45 with no GPU.
The first placement held 35 ps in reserve during hold repair. The constraints
remain 1200 ps, 120 ps IO, 5 fF load with propagated clocks.

| Global route or incremental repair | SS setup ps | SS hold ps | Negative setup / hold endpoints |
|---|---:|---:|---:|
| Original pipeline, independent replay | −95.2557 | −18.9789 | 140 / 227 |
| Original pipeline with timing repair | −93.1674 | +23.6117 | 116 / 0 |
| Revised RTL, fresh global route | −100.4511 | +20.0795 | 61 / 0 |
| First setup and hold pass | −55.6301 | +20.0795 | 16 / 0 |
| Second setup pass after rerouting | −13.7523 | +20.0795 | 1 / 0 |
| Clock buffer, literal ties and fresh global route | +7.2703 | +20.0795 | 0 / 0 |
| Independent reload and fresh global route | +7.2703 | +20.0795 | 0 / 0 |

The first timing-clean database still exported four undriven nets. Formality
reported FM-399 and failed verification. OpenDB stored literal constants on
`one_` and `zero_` with POWER and GROUND types. The exported Verilog lost
those drivers, including bit zero of `accepted_node_mask_o` and
`nucleus_mask_o`. The final database has 420 TIEHI and 34 TIELO instances,
one per constant load or output. No constant assumptions were added to the proof.

Formality X-2025.06 verified the Yosys mapped netlist against the final
global-route netlist using the project's ASAP7 sequential models and
TT combinational Verilog. All 6,988 compare points passed, including
381 outputs and 6,607 registers. There were no unmatched points. This
gate-to-gate proof is separate from RTL-to-DC verification. The pre-tie
reports in `eco/ss06` and `eco/ss07` are diagnostic only.

The final ECO inserts one `BUFx2_ASAP7_75t_R` on the clock branch of
`_48990_`. The next SS path from this register retains +101.5268 ps.
A SHA-256 check ties that instance name to the exact pre-ECO netlist.
A different mapping or placement requires fresh endpoint analysis.
The last two runs agree on the output netlist hash, design area 4,888 µm²,
wire length 197,976 µm, zero GRT overflow, TT setup +337.9862 ps, TT hold
+33.4796 ps, zero reported TNS and 15.4721 mW TT vectorless power
(activity 0.15, duty cycle 0.5). The SDC content after the timestamp is
identical before and after the ECO.

**Slew and capacitance checks pass in both corners.** The tied
intermediate route had 645 over-limit slew pins and one capacitance
violation. These traced back to 24 nets. The new phase splits the
spatially sorted loads of 20 combinational gates between the original
and a duplicate, and changes four DFFHQNx1 cells to DFFHQNx2. It
does not duplicate state or modify the clock tree. Checks use the
worst reported pin in each corner as well as the violation lists.

| Corner | Max slew slack (ps) | Max capacitance slack (fF) | Violations |
|---|---:|---:|---:|
| TT | +71.8616 | +5.5082 | 0 |
| SS | +5.1908 | +6.2498 | 0 |

The minimum setup margin is only
7.2703 ps. This evidence covers standalone predictive ASAP7 with estimated
global-routing RC. It does not establish detailed route DRC, extracted timing,
foundry signoff or chip-level closure.

Run with an assigned `OR_CPUS`, prepared ASAP7 platform and `PD_ROOT`.
The first command writes the placement and initial global route.
The second performs the two repair passes, inserts the buffer only on
the matching checkpoint, connects physical constant drivers, repairs fanout, compares two
fresh global routes and checks gate equivalence with Formality.

```bash
flow=synth/dc_fm_openroad
OR_THREADS=1 bash "$flow/run_asap7_7nm_signoff.sh" "$GROQ_RUNS/pipe-new" sampler_pipe
bash "$flow/run_sampler_eco.sh" "$GROQ_RUNS/pipe-new/sampler_pipe" "$GROQ_RUNS/pipe-eco"
```

Archived on rgsver under `lpx_rgsver_2dd55d9`. See `ss02/sim`,
`ss02/grt/sampler_pipe`, `eco/ss01` and `eco/ss04` through `eco/ss07`. The tied
intermediate is archived in `eco/tie03` and `tie04/replay`. The final
electrical ECO in `package02/result/{fanout,replay}` reproduced the
independently generated `eco/limits04` netlist byte for byte. The two
fresh global routes agree on timing, worst slew and capacitance,
area, wire length, TT power and netlist hash. The final mapped-to-routed
proof is in `package02/result/fm`. Use the installed container's read-only
`/repo` mount for the Tcl helpers. The revised chip RTL passed Verilator
CDC 0/1, six VCS/UVM cases and the Stories260K server self-test in
`check01/step0`.

```bash
r="$GROQ_RUNS/package02/result"
python3 -B synth/dc_fm_openroad/check_sampler_eco.py --check-limits "$r/fanout" "$r/replay"
```

## Historical standalone comparison at `1baab4d`

The source hashes and measured values are in
[`sampler_standalone_asap7_grt`](../synth/dc_fm_openroad/ppa_measured.json).
The two serial runs on `node02` used CPU 50, one OpenROAD thread, Yosys
0.53+81 with slang, the project DFF map, ABC and OpenROAD
v2.0-17598-ga008522d8. The period was 1200 ps with 120 ps I/O delays,
a 5 fF output load and propagated clocks. Global routing estimated wire
parasitics. Power uses a uniform 0.15 activity factor and 0.5 duty cycle.

| Standalone sampler | Baseline | Pipelined |
|---|---:|---:|
| TT setup slack (ps) | −5598.2446 | +332.8329 |
| TT hold slack (ps) | +34.0373 | +14.4333 |
| SS setup slack (ps) | −8893.2256 | −95.2557 |
| SS hold slack (ps) | −0.1003 | −18.9789 |
| Design area (µm²) | 3138 | 4790 |
| Total wire length (µm) | 152681 | 194425 |
| TT vectorless power (mW) | 4.03734 | 15.39530 |
| Global routing overflow | 0/0/0 | 0/0/0 |

The worst SS setup path starts at the fifth sorter register and ends in
weight generation. The SS hold path starts at `logits_i[122]`. TT meets
the specified period for this block. Both SS slacks were negative on that revision.
These estimates do not establish full-chip closure, detailed routing DRC,
extracted STA, workload energy or signoff against a foundry PDK.
