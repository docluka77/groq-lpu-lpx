# Native Q12 synthesis and equivalence

[Execution contract](NATIVE_Q12.md) · [Measured blocks, warnings and hashes](native_q12_lec.json) · [DC and FM runner](../synth/dc_fm_openroad/run_native_q12_lec.sh) · [Report validator](../synth/dc_fm_openroad/native_q12_receipt.py)

## What was verified

Design Compiler X-2025.06-SP4 mapped nine RTL blocks individually on
rgsver (node02). Formality X-2025.06 compared each emitted Verilog
netlist against the same frozen SystemVerilog inputs using DC's SVF.
All **94,629** compared points passed. The reports show zero failing and
zero unmatched points. The passing rows contain only register and port
points, with zero latches, black-box pins, black-box nets, loops or cuts.

| RTL design | Configuration | Ports | DFFs | Passing |
|---|---|---:|---:|---:|
| groq_vxm_q12_lane | Signed Q12 arithmetic | 65 | 294 | 359 |
| groq_q12_exp | Causal mask and exp index | 11 | 43 | 54 |
| groq_q12_root | Integer square root | 33 | 600 | 633 |
| groq_q12_div | Rounded signed quotient | 34 | 728 | 762 |
| groq_sxm_slice | 16 lanes × 32 bits | 1,025 | 8,705 | 9,730 |
| groq_icu_slice | Eight issue slots | 1,674 | 952 | 2,626 |
| groq_head_reduce | Default gather and argmax | 1,054 | 2,622 | 3,676 |
| groq_retire_port | Default parameters | 173 | 1,321 | 1,494 |
| groq_mem_slice | Four banks × 128 rows, SECDED, behavioral storage | 152 | 75,143 | 75,295 |
| **Total** | **Nine separate proofs** | **4,221** | **90,408** | **94,629** |

The structural flow uses the Synopsys example library `class.db`, a
100 ns clock constraint and disabled design-rule fixing. These data do
not measure a manufacturable clock rate, power, area, or routing. The MEM
proof includes its storage. One slice was verified once. The KV wrapper
uses four copies. The 16 VXM lanes also share one block proof.

DC `analyze` accepted all 26 source entries in the native manifest,
including the top. The cluster now omits ten simulation-only input
defaults in synthesis. All ten signals are wired explicitly in this build.
The reducer stores low and middle bytes on accepted planes. The native
cluster separates its payload enables from asynchronous reset of control
and valid bits. The final native VCS/UVM traces still match all 374,592
integers and the archived files. The [cluster test](../uvm_tb/vcs/native_layer/tb.sv)
exercises the interconnect, lookup tables, reductions, reservation state,
program and storage arrays. The complete cluster, those glue paths and
`groq_lpu_chip_top` have no new top-level DC netlist or LEC result here.

## Diagnostics that remain visible

* DC's nine **pre-map** `check_design` reports contain 757 warnings.
  There are 147 unloaded cells, 84 unloaded nets, 133 unused ports,
  65 input-to-output connections, 264 shared output connections and
  64 constant output bits. Examples include spare host inputs on the
  standalone memory, tied sign-extension bits and constant ICU row bits.
* DC's main logs contain 336 warning lines, including 283 UCN-1 messages,
  19 implicit sign conversions, 8 package parameter declarations and 9
  OPT-1303 messages. DC converts the legacy low mapping effort to medium.
  The separate full-file analysis has one VER-329 package warning.
* The FM logs contain 35 warning lines. Eight FM-399 reports list 0 RTL
  and **467 implementation** undriven nets. The validator joins the
  individual names in `fmwork/formality.log` to the DesignWare module
  declarations and parent instances. **285** reported outputs are omitted
  from named connections. **182** connect to individual unused wires,
  checked for one declaration, one pin and no further uses. No reported
  bit drives another parent load. This is a check of this DC output
  format and these warnings only. The script fails on unrecognized
  connections. [Negative tests](../synth/dc_fm_openroad/test_native_q12_receipt.py)
  exercise a connected carry, extra load, changed bit order, incorrect
  width and truncated log. Other FM diagnostics include creation of work
  directories, checksum-file notices, default nettype and signedness.

Counts refer to the respective log streams. A zero-warning Verilator
result does not imply zero DC or Formality warnings.

## Reproduction

Use an authorized Synopsys environment and an unused absolute path in
`PROOF`. Set `GROQ_SYN_ROOT` to the DC installation containing
`libraries/syn/class.db` when the site environment requires it. On
rgsver the existing [FM launch helper](../synth/dc_fm_openroad/fm_local.sh)
used the host's own IPv4 address via `GROQ_FM_LOCAL_IPV4`. Each tool
was pinned to one logical CPU. At most three block workers shared
CPUs 44–46. Each proof uses a fresh directory. An early batch with
changed inputs was discarded. The reducer was remapped and reproved
after the payload-enable change. The validator rejects stale source
hashes, duplicate proofs, missing blocks and nonzero batch statuses.

```bash
set -eu
flow=synth/dc_fm_openroad
python3 -B "$flow/test_native_q12_receipt.py"
bash "$flow/run_native_q12_lec.sh" "$PROOF"
python3 -B "$flow/native_q12_receipt.py" "$PROOF" > "$PROOF/summary.json"
```

Pass multiple batch roots or individual proof directories to the
validator for a sharded run. Keep the original logs and paths until
validation is complete. The checks cover RTL, Tcl, emitted netlists and
SVFs. Generated files may contain run-specific metadata. The published
hashes identify this run.
