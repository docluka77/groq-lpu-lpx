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

## Direct equivalence remains open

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
