# MEM address preselection and full-chip clock groups

## Decision

Enable address lookahead in both LPU memory slices. On the reduced chip
the SS ICU search gained 26.1583 ps, MBIST gained 70.1517 ps and the
number of failing core endpoints fell by 128. TT core WNS lost 0.8869 ps.
Setup is still open in both corners. The new first target is the
low-precision DOT engine. This is an engineering implementation choice.
No claim is made about a proprietary Groq memory port.

The reference is `a99c70dc3afbce48620afcc4483bac32554bf2f7`.
Its RTL matches the existing NIM map. The rejected [SRAM row decoder](SRAM_WRITE_DECODE.md)
is absent. Both sides of this comparison use the same new buffer policy.
The previous [routed estimate](CHIP_ASAP7_DUAL_CORNER.md) is a different
design and physical stage. It supplies no timing, power or routing
evidence for this change.

## Port contract

* Preview the opcode, stream selection, addresses, write bank and AGU
  selection directly from the two 144-bit instructions. Issue still
  qualifies the transaction. With X or Z on issue, the preview preserves
  the old ICU ternary merge in simulation.
* A write offer needs both a write-capable opcode and a present selected
  stream. A dual-bank instruction can issue its secondary read with an
  empty write stream. Keep the registered read-bank selector on the
  issued instruction and keep write data on the original path.
* `groq_mem_slice.EARLY_WRITE_ADDR` defaults off. The LPU enables it
  and drives the new `stream_in_offer` input. Standalone users tie that
  input low in legacy mode. Host writes retain priority. The preview
  selects an address, with no authority to enable a macro, perform a
  write or advance an AGU. Inactive addresses may change. Active pins,
  conflict reporting, repair, BIST and observed read results must agree.
* No instruction, compiler scheduling, pipeline latency, initiation
  interval or chip port changes. The experiment adds no timing exception.

The flattened netlists retain paths from `effective_icu_en` to all
24 bank address bits (two sides, four banks, three bits). A separate
offline graph walk stops at the host write enable, two bank bits and
three address bits on each side. Under that diagnostic boundary the
count changes from 24 to zero. The remaining host path is real. All
STA searches include it. Structural reachability alone cannot show
that a logical path can be sensitized.

Before the change the SS ICU report reached west bank 2 address bit 2 at
1382.8618 ps and its endpoint at 1889.7249 ps. It now reaches VXM stage
one, lane 5, `nl_o[6]` at 1859.0995 ps. TT still reaches east bank 2
bit 2 through the host write path at 934.2516 ps, with endpoint arrival
1231.8574 ps. The different endpoint setup checks matter when comparing
arrival times and slack.

## Timing evidence

Yosys 0.53+81 and standalone OpenSTA 2.6.0 used one Superlane,
reduced FF storage, predictive ASAP7 RVT libraries and the same SDC
bytes. Clocks are ideal at 1200 ps core and 2400 ps host. No placement,
wire RC, CTS, detailed route or extracted delay is represented.
TT is 0.70 V at 25 °C and SS is 0.63 V at 100 °C. Values below are ps.

| Group | Prior WNS | New WNS | Prior failing | New failing | Prior negative sum | New negative sum |
|---|---:|---:|---:|---:|---:|---:|
| TT core setup | −954.2014 | −955.0883 | 12,492 | 12,482 | −1,440,033.6009 | −1,330,152.7013 |
| SS core setup | −2051.9915 | −2048.9241 | 33,994 | 33,866 | −16,309,699.4043 | −15,998,486.0020 |

Each sum uses one worst slack per endpoint from the four-decimal
report. Both maps and corners have the same worst logical path from
`csr_dot_mode[2]` to `gen_lpx_engines.u_lpx_dot.tree_sum_comb[28]`.
The directed searches below answer narrower questions.

| Search | Prior TT | New TT | Prior SS | New SS |
|---|---:|---:|---:|---:|
| ICU enable | −83.7044 | −57.5061 | −719.5244 | −693.3661 |
| MBIST | +231.1986 | +277.6266 | −257.0027 | −186.8510 |
| APB telemetry | +203.3228 | +217.0385 | −244.2458 | −225.7277 |
| PC row inputs | +382.8229 | +398.8184 | −28.3858 | −13.0774 |
| MXM product | +49.1390 | +51.2353 | −538.0881 | −535.8034 |
| MXM reduction | −67.0662 | −68.8633 | −710.2568 | −712.8649 |

SS failed PC row inputs fell from 9 to 3 of 64. Failed MXM product
inputs fell from 6,157 to 6,080 of 8,192, while their negative sum
worsened from −1,881,641.0399 to −1,898,869.9474 ps. The reduction
also lost 2.6081 ps in SS and 1.7971 ps in TT.

| Worst slack or count, identical on both maps | TT | SS |
|---|---:|---:|
| Core hold | +42.3979 | +62.6402 |
| Host setup | +1922.5621 | +1758.4227 |
| Host hold | +46.6328 | +67.2266 |
| Recovery | +959.9679 | +847.7304 |
| Removal | +133.3149 | +201.4131 |
| Slew / capacitance violations | 0 / 0 | 0 / 0 |

### Coverage and limits

Each map has 87,536 flop D pins and 754 output bits. The setup and
hold endpoint sets match across corners, with 87,180 core and 1,062
host endpoints. The 40 warnings trace to 37 constant D inputs and three
constant ports. `csr_pready_o` is high and both DMA ready outputs are low
in this configuration. A constant D need not imply a constant Q.
The remaining eight are the two four-bit FIFO Gray pointer synchronizer
first stages between asynchronous clocks. The audit checks the source,
MSB alias, direction and second-stage connectivity. No endpoint remains
unclassified. This does not measure synchronizer MTBF, physical skew
or coherent bus transfer.

Each reset search includes 61,162 core, 841 always-on, 1,064 AXI
and two software-triggered reset pins for a total of 63,069. An initial
checker expected only three launch groups. The revised checker includes
both software-triggered pins and verifies the four distinct launches.
Raw asynchronous reset behavior and routed recovery/removal remain open.

### Why both maps were rebuffered

The earlier cone-only buffer experiment left other nets with extreme
loads. One TT observation selector drove about 8,603 fF against a
46.08 fF limit. Its extrapolated delay makes the older full-group WNS
unsuitable for estimating an RTL gain. The first extension with internal
sources still left violations on primary inputs. The opt-in
`--all-data` pass covers high-fanout data sources including inputs,
excludes clocks and treats the selected reset domains separately.
Legacy options remain available. The STA replay itself inserts no
buffers. Both inputs to the comparison already contain them.

| Measure | Prior (EB) | New (GB) |
|---|---:|---:|
| Raw mapped instances | 784,565 | 784,575 |
| Raw mapped area, µm² | 103,743.31932 | 103,724.91936 |
| Inserted buffers | 45,407 | 45,563 |
| Added area, TT INVBUF Liberty, µm² | 8,314.43454 | 8,343.82782 |
| Sum before tie insertion, µm² | 112,057.75386 | 112,068.74718 |
| Buffer cut inputs / outputs | 4,787 / 582,176 | 4,841 / 584,751 |

Raw area fell 18.39996 µm². Including buffers the sum rose 10.99332 µm².
These are cell sums. They exclude placement overhead and the clock tree.
Both ECOs collapse back to their respective raw netlists. Formality
passed both extracted buffer cuts with zero unmatched points. Each
checks connectivity from the original source to its sinks. Full SoC
RTL-to-gate equivalence is still open.

## Functional evidence on the candidate

* Verilator 5.054 passed raw `-Wall` with AXI CDC off and on. VCS
  X-2025.06-SP1 passed `chip_commercial` 6/6 and `prog_cluster` 6/6
  each in default and INT8-only builds. The three sets also passed
  with the external ASAP7 functional RAM view. The server self-test
  passed. One-, two- and four-lane KV ingress, backpressure and DMA
  sleep checks passed with inferred and external RAM.
* The side-by-side VCS test checked 8,672 macro pin observations over
  273 cycles, including 132 reads, 16 conflicts, eight AGU checks,
  two spare checks and four X/Z probes. Unknown issue is probed before
  the clock edge. Other X/Z field tests also clock the design.
  Two 238-cycle stress runs covered both pipeline selections against
  the parent. The older NIM reference passed again in both selections.
* The macro-pin oracle passed 35 SAT checks across seven configurations,
  including three with early selection. Five private mutations each
  produced the expected counterexample for early commit, missing stream,
  missing host priority, early AGU step or incorrect repair selection.
  Bitwuzla BMC and cover passed for the 40-step retirement and 16-step
  dual-bank contracts. These tests have finite depth.
* Formality X-2025.06 compared the LPU RTL directly against its parent.
  All 100,681 compared points passed by name, zero unmatched. The tool
  lists 4,148 constant and 56 unread registers separately. The proof
  uses address width 3, both floating MXM paths off, VXM stage 1 and
  registered PC rows. It does not cover every parameter combination.
* 37 Python tests passed for clock groups, buffer trees, graph
  reachability, constant classification, endpoint accounting and IO.

### Counted VCS results

Freeze the count at the first two completed decode suites. Count each
manifest case once even if another implementation also ran. The 43-suite
denominator is the number of `uvm_tb/vcs/*/tests.tsv` files.

| Evidence under `memaddr01/` | Suites | Pass | Expected failure |
|---|---:|---:|---:|
| `full21` plus `fix_fwht` | 21 | 59 | 16 |
| `chip1/vcs`, `reg2/default`, `reg3/sg13` | 3 | 13 | 0 |
| `proj2/default` | 2 | 10 | 0 |
| `decode5` through `stories_decode_network` | 2 | 2 | 1 |
| Total | 28 | 84 | 17 |

All counted verdicts and failure tags agree with the manifests. Fifteen
suites remain outside this snapshot. The first FWHT input preparation
failed before simulation because the local environment lacked
`safetensors`. The replay used `--fwht-vectors` with the retained
160-beat Qwen2.5-1.5B fixture. The complete input checksum list
matches the previous verified run. The failed preparation remains in
`full21`. An early projection wrapper stopped in its host check.
`proj2` is the independently completed run.

Both MXM builds executed the same ten [real-weight projection programs](LAYER0_READBACK.md).
Per build the reader checked 26,880 readback words and 143,360 signed
partial dots. The host produced 2,816 INT64 reductions and 1,792 final
values. All numeric fields match the prior archive after excluding
per-run simulation log digests. This is a selected Layer 0 workload.
Qwen generation, full-layer perplexity and hardware-only K reduction
are outside the evidence. The long-context suites here used the
default schedule.

## Reproduction and evidence

Use [the WSL environment](WSL_RECOVERY.md) with an absolute checkout
in `REPO`, the existing `ASAP7_PDK`, an available pinned CPU in
`OR_CPUS` and a fresh absolute path in `run`. Run from the repository
root. Check out the parent independently to produce its raw map or
reuse the raw map after verifying the digest in
[`ppa_measured.json`](../synth/dc_fm_openroad/ppa_measured.json).
Apply the same scripts, buffer flags and reference SDC to each map.

```bash
set -euo pipefail
mkdir "$run"
f=synth/dc_fm_openroad
for mode in fm pairs stress stress-pipe; do
  bash "$f/run_mem_preselect.sh" "$run/$mode" "$mode"
done
bash "$f/prove_mem_host_ports.sh" "$run/ports"
bash "$f/mutate_mem_offer.sh" "$run/mutants"
bash formal/turbo_schedule/run.sh "$run/turbo"
(cd "$f" && python3 -B -m unittest test_chip_groups test_chip_trees \
  test_chip_data_trees test_chip_unconstrained test_chip_mem_cone \
  test_chip_census test_chip_io)
bash "$f/run_asap7_7nm_signoff.sh" "$run/map" chip_map
map="$run/map/chip_top_v2_lpx_7nm/groq_lpu_chip_top_mapped.v"
export OR_FETCH_ROWS=1 OR_BANK_ENDPOINTS=1 OR_TREE_DIAGNOSTICS=1
if [[ -z ${OR_REPLAY_SDC:-} ]]; then
  bash "$f/run_chip_map_sta.sh" "$map" "$run/reference"
  export OR_REPLAY_SDC="$run/reference/map.sdc"
fi
export OR_ALL_SYNC_RESETS=1
python3 -B "$f/insert_chip_trees.py" "$map" "$run/trees" \
  --bank-taper --core-reset --cone-limit 18 --control-taper --row-inputs --all-data
eco="$run/trees/groq_lpu_chip_top_mapped.v"
bash "$f/run_chip_trees_lec.sh" "$map" "$eco" "$run/proof"
bash "$f/run_chip_group_sta.sh" "$eco" "$OR_REPLAY_SDC" "$run/groups"
bash "$f/run_chip_map_sta.sh" "$eco" "$run/dual"
python3 -B "$f/check_chip_resets.py" "$run/dual" "$map" "$run/proof"
python3 -B "$f/chip_mem_cone.py" "$eco" --host-boundary --sta "$run/dual"
python3 -B "$f/chip_unconstrained.py" "$eco" "$run/groups"
python3 -B "$f/check_chip_census.py" "$eco" "$run/groups"
```

Use `compare_chip_map_sta.py` on the two final `dual` directories.
The new group reports are in `groups/groups.json`. A fresh SDC may
differ in the generated date header. Verify the constraints and share
one file between both runs.

Measured on WSL Ubuntu-24.04, host `HC-202609011030`, under
`/home/ubuntu/groq_runs/recovery_e5565ee`. Jobs were pinned to CPU
16 or 17 with one worker per launch, no GPU. Prior raw map
`nim01/mapE`, candidate `memaddr01/mapG`. Under `memaddr01`, the
paired suffixes `EB` and `GB` identify `trees`, `proof`, `groups`,
`dual`, `boundary` and `census`. Use `resetsEB2.json` and
`resetsGB.json`. The preliminary `dualGT` script checksum changed
during the run and that output is excluded. Both accepted STA runs
used matching flow and library fingerprints. Simulation evidence also
includes `reg1`, `reg2`, `reg3`, `fm1`, `turbo1` and `manifest28.json`.
Keep local model inputs, PDK, gate netlists and EDA logs out of Git.
