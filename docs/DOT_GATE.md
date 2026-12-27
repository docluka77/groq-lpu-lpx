# DOT gate evidence at 16 lanes

The corrected [mode 5 implementation](DOT_E4M3.md) and its standalone
ASAP7 netlist agree on the exercises below. The netlist comes from the
actual Yosys/ABC map. The simulation uses all 16 lanes, or 32 packed
sub-lanes, with an asynchronous reset and two register stages.

## Which design was checked

The RTL is from `a01898d` and is byte-identical at `10cb319`, the
checkout used to run this test. On WSL Ubuntu 24.04 host
HC-202609011030 we bound the flow to logical CPU 17. The decode
regression shared this CPU. CPU 16 was running the chip flow. No
wall-clock speed comparison is intended.

| Artifact | SHA-256 |
|---|---|
| Production DOT RTL | `4d5d6e52da8e8654d2c21d087268a963cfe906a709ed4466699452850464dcee` |
| Unbuffered mapped.v | `d6d65f66619f76868f29feb474d6fd55201540123e6c06762f7834f2b063a5d3` |
| Mode 5 port trace | `9518271b71a5bbb32205a6f1670ec466fa2241de64853681699c43147654c1be` |

[The mapper](../synth/dc_fm_openroad/run_dot_map_probe.sh) used Yosys
0.53+81 with slang, the project ASAP7 DFF mapping and ABC with the
TT RVT combinational library. The test checks the input and output
manifests before consuming `mapped.v`. This is a fresh standalone
implementation. It does not contain the rest of the flattened chip.

## VCS X-2025.06-SP1

[The port comparator](../uvm_tb/vcs/dot_e4m3/tb_mapped.sv) samples
all 105 bits, including cycles with valid low. It rejects an unknown
on either side, checks valid timing separately and tests asynchronous
clear before the clock edge. All eight mode encodings occur on returned
transactions. Two are reserved encodings. No new precision mode is
implied.

| Test | Observed result |
|---|---|
| Mixed inputs, bubbles, accumulation and reset | 8,192 edges, 5,300 valid returns, 4,101 nonzero unaccumulated results, 17 resets, zero mismatches |
| Two consecutive mode 3 issues after reset | 4,608 then 9,216 on the raw accumulator, with 4,608 at each unaccumulated output |
| Single-bit negative control | Forcing accumulator bit 0 on sample 3 produced 9,217 and the expected comparator failure |
| Mode 5 independent Python oracle | 65,536 scale pairs × four streams, 262,144 samples, zero failures and byte-identical RTL and gate traces |

The negative control initially exposed a launcher problem. On this
installation a VCS fatal diagnostic can return process status zero.
The wrapper now requires the exact failure site, sample, reference
and corrupted vectors, and rejects any positive completion in that
log. The complete rerun passed.

VCS used the PDK TT AO, INVBUF, OA, SIMPLE and SEQ Verilog models,
including the sequential UDPs. The combined simulation only renames
the gate module declaration and verifies the inverse change. The
scale sweep uses the same stimulus as the RTL regression with the
flattened parameter removed. No extracted parasitics or SDF were
applied. These finite tests cannot establish arbitrary-input
equivalence, timed gate behavior or production signoff.

## ASAP7 direct equivalence remains open

Formality X-2025.06 read the original SystemVerilog and the unbuffered
netlist without a sum cut, mode constraint, SVF or arithmetic
substitution. It used the PDK combinational Verilog and the project's
[sequential models](../synth/dc_fm_openroad/asap7_seq_true.v). Those
models express the inverted QN behavior directly, separately from
the VCS UDP test. The log includes repeated UDP declaration and
narrow constant warnings.

All 281 primary inputs matched. There were 110 comparison points
matched by name and 159 by signature, covering 164 register bits
and 105 outputs with zero unmatched. The external wall-time limit
of 950 seconds expired during verification. The launcher recorded
status 124 and the tool logged SIGTERM. There was no final proof
or counterexample. None of the matched points are counted as a new
LEC pass. The failed attempt and its input digests remain available.

## Rebalanced direct proof

The current [standalone DC flow](../synth/dc_fm_openroad/dc_dot_ultra.tcl)
uses verification priority on the 64 sign subtractors only. It leaves the
15 reduction adds and 16 INT8 multipliers available to DC for datapath
optimization. Disabling register merging in this block preserves all
164 register bits for individual comparison. The script checks the count
before compilation. The operator names depend on the 16-lane elaboration
and source line numbers.

| Trial in `full48_4ab2e8c` | Priority | Register merging | Passing / matched | SVF accepted / total | Levels | Setup | Cell area |
|---|---|---|---:|---:|---:|---:|---:|
| dcSVP1 | All 95 | Default | 269/269 | 1007/1007 | 138 | −58.42 | 68,602 |
| dcSVPghm | None, hierarchy map requested | Default | 238/269 | 996/1002 | 54 | −33.36 | 70,527 |
| dcSVPlane | 16 multipliers, hierarchy map requested | Default | 238/268 | 1051/1057 | 65 | −33.78 | 66,716 |
| dcSVPsign | 64 subtractors | Default | 267/267 | 1180/1180 | 56 | −33.94 | 72,974 |
| dcSVPlocal | 64 subtractors and 16 multipliers | Off | 269/269 | 1177/1177 | 67 | −35.78 | 73,731 |
| dcSVPkeep | 64 subtractors | Off | **269/269** | 1177/1177 | 58 | −34.20 | 72,702 |

The two hierarchy-map trials reached the proof time limit with 31 and 30
open points respectively. The first regenerated the old gate netlist byte
for byte except for the date. In the multiplier trial sum bit 30 was absent
from the match. With sign priority and default merging, bits 30 and 31
were absent. Neither reduced set meets the original 269-point requirement.

The selected run proved all 105 outputs and 164 DFFs directly, including
`s1_tree_sum_q[31:1]`, with no cuts, assumptions on operating mode,
substitute arithmetic model or retiming. The matcher also paired all 281
primary inputs. No failed, unmatched, aborted or unverified points remain
on this build. The FM log reports undriven implementation nets during
design checking. The direct comparison covers the listed compare points.

Against the first full proof the selected build reduces logic depth from
138 to 58 at a cost of 4,100 cell-area units. It has 43,957 leaf cells.
Both setup and hold (−0.28) still fail in the DC example library at
period 1.20. These figures do not measure the ASAP7 chip. Tool versions,
host, core, I/O delays and FM time budget are the same as below. Use the
commands below on the current checkout for this build. For the first
95-operator proof, replay both synthesis and the source-bound checker
at `ee2c0da`. See `dot_dc_priority_sweep` in
[ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json) for the
five additional comparisons and file hashes.

## Direct proof on a fresh DC netlist

Formality X-2025.06 proved **269/269** compare points on the 16-lane DOT
from `4ab2e8c`. This includes all 32 bits of `s1_tree_sum_q`. The original
31 unverified reference names are present in the new passing report. The
previous DC netlist retains its inconclusive result. The separate Yosys
ASAP7 comparison is still open.

After restoring the prior session, `analyze_points -unverified` identified
a rejected datapath merge and recommended verification priority on
95 operators. The first DC script at `ee2c0da`
selected those 15 adds, 16 INT8 multipliers and 64 subtractors before
`compile_ultra`. A count mismatch stops synthesis. These names depend on
elaborated source lines. Regenerate the list if the RTL changes.
The RTL, parameters, clock, I/O delays and FM comparison script stayed
identical. No arithmetic reference substitution, user cut, mode assumption
or retiming was applied.

| DC X-2025.06-SP4 example library | Archived default | Verification priority |
|---|---:|---:|
| SVF accepted / total | 996 / 1,002 | 1,007 / 1,007 |
| Passed DFF bits / output bits | 133 / 105 | 164 / 105 |
| Unverified bits | 31 | 0 |
| Leaf cells | 39,965 | 41,296 |
| Cell area in library units | 70,527 | 68,602 |
| Setup / hold slack at period 1.20 | −33.36 / −0.28 | −58.42 / −0.28 |

Preserving the operator boundaries costs setup margin. This establishes
a verification flow on `class.db`. It leaves the 1200 ps ASAP7 chip
implementation and its timing targets unchanged. The new FM comparison
matched 281 inputs and all 269 points by name. It had zero unmatched,
failed, aborted or unverified points, black-box pins or cuts. The logs
still report signedness conversions, a missing SVF checksum file and no
hierarchical map guidance. The archive includes independent SHA-256
manifests for the input and output files.

Run on HC-202609011030, WSL Ubuntu 24.04, CPU 16, one core, with VCS on
CPU 17. Local archive `full48_4ab2e8c/dcSVP1` under the recovery root.
See `dot_dc_svp` in [ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json)
for artifact digests. To repeat in a fresh directory with the DC and FM
environments configured, run from the repository root.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
: "${GROQ_SYN_ROOT:?DC installation}" "${OR_CPUS:?one CPU}" "${OUT:?fresh output path}"
export GROQ_SYN_ROOT OR_CPUS GROQ_FM_VERIFY_LIMIT=0:05:00
timeout -k 60s 1100s bash "$f/run_dot_dc.sh" "$OUT"
python3 -B "$f/check_dot_dc.py" "$OUT"
python3 -B "$f/test_check_dot_dc.py" -v
```

## Separate DC Ultra comparison with native SVF

The [DC launcher](../synth/dc_fm_openroad/run_dot_dc.sh) synthesized the same
16-lane RTL with DC X-2025.06-SP4, DesignWare and the example `class.db`
library. It wrote a Verilog netlist, DDC, SDC and native SVF. The standalone
`compile_ultra` result has 39,965 leaf instances including 164 sequential
cells. The example library reported setup slack −33.36 and worst hold
−0.28 at period 1.20 in its own time units. These values have no ASAP7
timing interpretation. No mode was fixed and no explicit sum cut, timing
exception or retiming was used.

The first combined launch reached an external 1,200 s limit after matching
269 points (exit 124). The repeat DC Verilog differs only in the date
comment. Using the new SVF, Formality X-2025.06 accepted 996 of 1,002
guidance commands. Six were rejected, including two datapath commands
dependent on the rejected merge operation 200. This dependency alone
does not establish the cause of the remaining proof difficulty. Both DC
and FM logged signedness conversions. FM also reported a missing SVF
checksum file. Netlist and SVF file hashes were verified separately.

| Strategy | Verify limit | Passing | Failing | Aborted | Unverified | Exit |
|---|---:|---:|---:|---:|---:|---:|
| Default | 42 min | 238 | 0 | 0 | 31 | 1 |
| s6 on the same netlist and SVF | 5 min | 238 | 0 | 0 | 31 | 1 |

Both results are **INCONCLUSIVE**. Exactly 133 register and 105 output
points passed. The 31 outstanding points are `s1_tree_sum_q[31:1]`.
Only bit 0 in that register passed. Neither run contributes to completed
LEC totals. The two efforts cover the same comparison. Both reported the
tool time limit. The hardware paths through this sum also warrant timing
work, but timing slack and formal convergence are independent measurements.

Use revision `4ab2e8c` for the original DC script in this section. The optional
limit lets the tool return point reports before an outer watchdog expires.

```bash
: "${GROQ_SYN_ROOT:?DC installation}" "${OR_CPUS:?one CPU}" "${OUT:?fresh output path}"
export GROQ_SYN_ROOT OR_CPUS GROQ_FM_VERIFY_LIMIT=0:42:00
timeout -k 90s 3400s bash synth/dc_fm_openroad/run_dot_dc.sh "$OUT"
```

The s6 diagnostic set `verification_alternate_strategy` to `s6` in setup
before sourcing `fm_equiv.tcl` and passed `GROQ_FM_VERIFY_LIMIT=0:05:00`.
The `dot_dc_ultra_diagnostic` entry in [ppa_measured.json](../synth/dc_fm_openroad/ppa_measured.json)
records the hashes and per-run status. WSL logs in `dot01/dcDot1`,
`dot01/dcDot2` and `dot01/dcDot2_s6` distinguish the three attempts.
The repeat and alternate run used logical CPU 16 on HC-202609011030.

## Why the previous archive is insufficient

The [historical script](../formal/prove_mxfp8_nvfp4_gate_equiv.ys)
and its [log](../formal/formal_mxfp8_nvfp4_gate_equiv.log) contain
two different checks. The first built both 16-lane sides from one
pre-ABC database. Simple equivalence discharged all 1,723 points.
Induction had zero points left. This checks a structural copy.

The second mapped a **single** lane and fixed mode 3 and both scales
at 127. SAT frame 1 asserts reset. Frames 2 and 3 compare outputs.
The first post-reset issue at frame 2 reaches stage one at frame 3
and the output at frame 4, outside that window. The archive cannot
validate a returned result, INT8 or the scale correction. Historical
generated summaries retain their original labels. Consult this scope
when interpreting the `gate_equiv_mxfp8_nvfp4` entry.

The read-only audit checks both success markers, the two sections,
the lane setting, the complete constraint and assertion windows and
the end of the run. The other 24 legacy logs are outside this audit.
Two of the full archive's required files, `formal_lpu_top.log` and
`formal_spec_decode_gate_equiv.log`, are excluded by the repository's
ignore rules and were absent locally. The full archive check still
requires them.

## Reproduce

Use the configured VCS, Formality, Yosys and OpenSTA environment,
an absolute `ASAP7_PDK` and a fresh absolute `OUT`. Bind `OR_CPUS`
to one available CPU. `GROQ_ARCHIVE_ROOT` can select a separate copy
of the archive. By default the reader resolves files relative to the
repository containing the script.

```bash
set -euo pipefail
f=synth/dc_fm_openroad
rtl=rtl/groq_mxfp8_nvfp4_dot_engine.sv
mkdir "$OUT"
python3 -B verify_all_marathon_artifacts.py --dot-archive
python3 -B formal/test_dot_archive.py -v
bash "$f/run_dot_map_probe.sh" "$rtl" "$OUT/map"
bash "$f/run_dot_gate.sh" vcs "$OUT/map" "$OUT/vcs"
timeout -k 90s 950s bash "$f/run_dot_gate.sh" fm "$OUT/map" "$OUT/fm"
```

Local receipts are under
`/home/ubuntu/groq_runs/recovery_e5565ee/dot01` in `gateMapS`,
`gateVCS1` (first launcher), `gateVCS2` (validated rerun) and
`gateFM1`. The mapper's STA figures use its **buffered** derivative
with a 1200 ps period and 120 ps data delay. Its TT/SS setup WNS
was −1032.8512/−2086.1833 ps. The [chip measurements](DOT_SCALE_TIMING.md)
have separate constraints, netlists and path ownership.
