# Native parameter SRAM and instruction banks

[Measured memory tests and parameter LEC](native_bank_measured.json) · [1RW wrapper](../rtl/groq_banked_sram.sv) · [Parameter banks](../rtl/groq_native_params.sv)

The original [port census](native_memory_ports.json) measured the RTL at
`5f0cd8c`. Its 105 asynchronous parameter reads include mutually exclusive
uses. The new parameter block takes one synchronous line request and up to
16 simultaneous table lookups. Loading and execution are separate phases.
A write consumes the port. No logic relies on the read value during a write
or when chip enable is low.

| Physical host index (128-bit words) | Contents | Access |
|---|---|---|
| 0–14,719 | 115 matrix tiles | 8 chips × 16 DMA beats per tile |
| 14,720–15,639 | 32 scales per tile | 1 line on launch, held through retirement |
| 15,640–15,799 | 2 RMS gains per layer | 512-bit half line |
| 15,800–15,959 | RoPE pairs | 256-bit quarter line |
| 15,960–24,151 | 512 embeddings | 512-bit half line |
| 24,152–24,575 | Reserved | Zero |
| 24,576–25,087 | 512 exponential entries | Low 32 bits, broadcast write |
| 25,088–25,600 | 513 sigmoid entries | Low 32 bits, broadcast write |

Eight 4,096 × 128 stripes receive consecutive words. At DMA beat seven,
stripes 0–6 can switch to the next line while stripe 7 keeps serving the
current beat through backpressure. Sixteen replicas of the shared LUT pair
provide one address per VXM lane without a multiport memory. The price is
sixteen physical copies and unused capacity at the ends of pages.

## Memory verification

The standalone [VCS test](../uvm_tb/vcs/native_sram/tb.sv) sweeps **one**
32,768 × 144 bank in page-interleaved order, all 3,072 loaded parameter
lines, 16,400 lane lookups and 17,480 DMA observations. Every chip holds
beat 7 for four cycles. This checks the synchronous data path independently
of the compiler and model weights. The IHP test uses the SG13G2 2048 × 64
hard macro's functional wrapper and core. The ASAP7 test uses the external
2048 × 39 model. The former has physical GDS and LEF views. The latter is
a predictive model. Neither test includes layout delays.

For `groq_native_params`, DC X-2025.06-SP4 kept **80** SRAM instances through
mapping (8 × 2 pages × 4 width slices plus 16 LUT replicas). Formality
X-2025.06 verified **5,784** points with **zero unmatched** after removing
a redundant page register on each single-page LUT. Both designs treat the
same SRAM interface as a black box. Logic uses class.db at a relaxed 100 ns
constraint. The proof does not establish memory contents, GHz operation
or equivalence of the complete cluster. DC emitted a name replacement
warning (UCN-4). FM reported the explicit memory boundaries and a checksum
file warning. The receipt independently checks input and SVF hashes.

## Reproduction

Use a fresh absolute `RUN`, one permitted CPU and the existing tool
environment. Set `VIEWS` to the IHP model directory, `ASAP7_PDK` to
the project platform and `GROQ_SYN_ROOT` to the DC installation.
Keep process affinity and tool thread limits consistent across runs.
The recorded node02 run used CPU 61 shared with existing work, one
worker, one library thread and no GPU. Wall time is not a performance metric.

```bash
set -eu
flow=synth/dc_fm_openroad
mkdir "$RUN"
taskset -c "$OR_CPUS" bash uvm_tb/vcs/native_sram/run.sh "$RUN/memory"
bash "$flow/run_native_banked_lec.sh" "$RUN/params" groq_native_params
python3 -B "$flow/native_bank_receipt.py" "$RUN/memory" "$RUN/params"
```

## Outer program memory

[IMEM receipt](native_imem_measured.json) · [RTL](../rtl/groq_native_imem.sv)

The ICU still owns the eight program counters. Each 144-bit slot uses its
own synchronous bank, with 16 pages of 2,048 rows and four 39-bit slices
per page. That is **512 macro instances**, with 4.5 MiB of logical data.
A host write of slot zero clears all seven peers in the same row. Later
slot writes only change the selected bank. The next fetch uses the current
PC during matrix and output stalls. It advances on an ordinary issue or
the last delay tick and holds on HALT. This lockstep profile accepts NOP,
NOP_DELAY and HALT. The standalone ICU supports additional operations.

On node02, DC retained 512 instances before and after mapping.
Formality verified **29,235 compare points** with zero unmatched compare
points and zero unmatched primary inputs or macro outputs. Its separate
unread category reported 72 reference points and zero implementation
points. The 512 SRAMs are explicit black boxes on each side. The proof
compares synchronous RTL with its mapped logic. Behavioral compatibility
with the previous asynchronous issue schedule needs a program replay.

The first launcher expected twice the actual number of pages. It stopped
after DC. After correcting the count, the rerun verified the hashes of
the saved inputs, reused the completed netlist and SVF and ran Formality.
DC emitted signedness, parameter and name-conversion diagnostics.
The measurements exclude layout and timing closure.

```bash
bash "$flow/run_native_banked_lec.sh" "$RUN/imem" groq_native_imem
python3 -B "$flow/native_bank_receipt.py" --imem "$RUN/imem"
```

## Integration in the eight-LPU replay

The compiler exports `banked.hex` for CFG space 0 and leaves the old
`parameters.hex` in the run directory for the independent inverse check.
Do not load the old image into the new CFG interface. The software checks
that the nonlinear tables are identical across all five layers before
sharing them. The [numerical receipt](native_layer_measured.json) contains
both digests, the new program hashes and the unchanged output trace hashes.

| Component | 2,048 × 39 instances in the native ASAP7 build | Derivation |
|---|---:|---|
| Outer IMEM | 512 | 8 slots × 16 pages × 4 slices |
| Matrix IMEM | 32 | 8 slots × 1 page × 4 slices |
| Parameters | 80 | 64 stripes/pages/slices plus 16 table copies |
| LPU SRAM | 256 | 8 LPUs × 2 slices × 4 banks × 2 subwords × 2 macros |
| KV | 64 | 4 slices × 4 banks × 2 subwords × 2 macros |
| Total before mapping | 944 | Observed independently in DC and Yosys |

The matrix image broadcasts eight slot outputs to all LPUs. Its read
address follows the scheduled PC including rearm, alignment wait and
saturation at 255. The KV instances use the existing whole-word SECDED
mapping. All stream byte strobes are active and host writes are disabled
at that boundary. The generic masked SRAM implementation is unchanged.

On node02, an initial DC run with the indexed scratch arrays ran out
of memory during elaboration (18,342,488 KB reported). Grouping the live
files into 62 local register arrays kept the same matrix and vector
write widths. DC then completed the top-level module elaboration in 15
CPU seconds and reported 555.62 MB at that point. Those figures exclude
child elaboration, linking and mapping. The run later produced the
hierarchical pre-map DDC with the count above. These are frontend
results. Full-cluster equivalence requires a completed mapping and a
separate proof.

The design is specialized for the compiled issue classes and legal
operand indices in this profile. Arbitrary multi-writer programs are
outside the tested schedule. The local register groups still have
combinational reads. The macro count excludes those groups.

## Full pre-map inventory

The [inventory](native_cluster_premap.json) checks the exact expected
instance path of each of the 944 predictive macros, down to the page
and column or the two 39-bit halves. The counts above agree between
the Yosys RTLIL hierarchy and the DC elaborated design. The input hashes
match for each RTL source. These counts precede technology mapping.

| Remaining logical storage | Arrays | Bits |
|---|---:|---:|
| Local operand registers | 62 | 434,176 |
| VXM lane tables | 128 | 327,680 |
| Retire ports | 8 | 10,432 |
| Native cluster | 10 | 9,469 |
| Elastic switches | 8 | 6,048 |
| Head reduction | 2 | 560 |
| Total | 218 | 788,365 |

The separate logical array count comes from Yosys 0.53+81 before
memory mapping. It includes ROMs and temporary arrays. Adding this
number directly to the SRAM capacity would mix two different measures.

* The first Yosys synthesis check reported 0 problems after opt_clean
  removed 94,774 unused cells and 641,460 wires. A diagnostic on an
  unoptimized copy of the hierarchy with repeated module definitions
  shared reported 6,208 undriven bits of the local CRC variable
  `crc8_byte_step.c`. The clean check is from the original hierarchy
  after optimization.
* DC X-2025.06-SP4 check_design reported 565,607 warnings. These include
  289,840 unloaded nets, 268,729 connections to power or ground, and
  7,038 other warnings, including 897 shorted output reports. The
  separate LINT-55 information message identifies the SRAM black box.
  The detailed counts remain in the inventory.
* The first integrated mapping attempt with these sources reached
  the top in pass 1 and exhausted its 17 GiB address-space cap.
  DC reported 15,171,464 KB allocated. Its 65,904,640-byte checkpoint
  precedes mapping. This run yielded no full gate netlist or LEC.
  All jobs ran on node02 with single-thread libraries and one CPU
  per process. The DC run started on CPU 61 and moved to 20 after
  the other workload on that core ended.

To audit the complete pre-map results, pass the directory containing
`initial.il` and `initial.stat`, followed by the DC directory containing
`dc.log` and `dc/elaborated.ddc`. Both launchers record their inputs.
The script reads only through the first Yosys structural check.

```bash
python3 -B synth/dc_fm_openroad/native_cluster_inventory.py "$pr/native_cluster" "$dc"
```

## Parameter block physical diagnostic

[Machine-readable results and file digests](native_params_grt.json)
cover only `groq_native_params`. On node02, Yosys 0.53+81 mapped the
block to ASAP7 RVT cells and 80 predictive 2048×39 abstracts. OpenROAD
v2.0-17598-ga008522d8 placed them in 1013.04 × 918 µm, built the clock
tree and completed global routing. The run used one logical CPU (61),
one thread and a 14 GiB container limit. The clock period was 2000 ps
with 10% I/O delays. Wire length was 1,669,279 µm and the router reported
0/0/0 overflow.

| Standard cell corner | Setup slack (ps) | Setup paths ≤ 0 | Hold slack (ps) | Hold paths ≤ 0 |
|---|---:|---:|---:|---:|
| TT | −310.8878 | 273 | −885.6379 | 3,039 |
| SS | −795.7521 | 1,024 | −1,223.9650 | 3,389 |

**Timing remains open.** The worst SS setup path runs from stripe 0,
page 1, width 3, read bit 7 to line_o[124]. The worst SS hold path
runs from data_i[38] to stripe 7, page 0, width 0, write bit 38.
There were 170 transition violations and zero capacitance violations.
The log also contains 20 STA-1212 Liberty warnings. TT and SS differ
for the standard cells. The two SRAM Liberty files have identical
tables after the library name. This measurement uses estimated global
route parasitics. Detailed routing, DRC, extracted timing and foundry
signoff remain outstanding.

In the repair experiment, setup recovery left violations. Hold repair
found 2,987 violating endpoints, inserted 8,559 buffers and stopped at
RSZ-0060. The table comes from a separate route starting at the saved
post-CTS ODB and SDC before either repair pass. No failed ECO is included.

The first diagnostic export left the padding net `zero_` undriven.
The accepted route inserted one TIELO per padding input, repeated
legalization and checked placement. OpenSTA lists 560 unconstrained
endpoints. The audit matched every one to the correct constant pin in
the exported netlist, including 16 × 7 unused LUT bits and 8 × 2 × 28
unused line bits. No other endpoints appear in that report. The first
export fails the same audit. No false paths were added.

To repeat the diagnostic, use a fresh output root with the existing
ASAP7 platform, compatibility image and a single allocated CPU. The
archived run used the checkpoint saved by the repair experiment.
The dedicated stop mode below saves that stage without running the
failed repair. The normal modes `native_params`, `native_imem` and
`native_cluster` insert ties before floorplanning and attempt repair.

```bash
flow=synth/dc_fm_openroad
bash "$flow/run_asap7_7nm_signoff.sh" "$out" native_params_cts
bash "$flow/native_route_checkpoint.sh" "$out/native_params" "$out/route"
cat "$out/route/measurements.json"
```

## Whole-layer IHP functional replay

[Model fingerprints, elaborated instance counts and trace hashes](native_ihp_measured.json)
come from a second complete native replay on node02. VCS X-2025.06-SP1
and UVM 1.2 ran with one job on CPU 61 and single-thread host libraries.
No GPU was used. These are the IHP SG13G2 130 nm functional models.
The results establish functional compatibility only. Timing and layout
of the predictive ASAP7 configuration are separate experiments.

| Storage | 2048×64 data macros | 4096×8 ECC macros |
|---|---:|---:|
| CFG stripes and table replicas | 48 | 0 |
| Outer program | 384 | 0 |
| Shared matrix program | 24 | 0 |
| 8 LPUs × 2 MEM slices | 128 | 128 |
| 4 KV slices | 32 | 32 |
| Observed total in each test | 616 | 160 |

The VCS-only [instance counters](../uvm_tb/vcs/native_layer/ihp_census.sv)
bind to the external macro models. A missing model fails the run.
Each of the three positive cases matched **124,864** Q12 integers.
All 5,568 records across the three traces were byte-identical to the
ASAP7 replay. The compiler images, PMU transaction counts and per-layer
metrics also matched the [banked baseline](native_layer_measured.json).
The cold append and missing exponential table produced KV_HISTORY and
NO_DENOM respectively. Each positive case issued and retired the same
number of operations. The five tests cover the scheduled 16-token
Stories260K workload and its 15+1 split.

Use a directory containing the named Verilog models and their sibling
`RM_IHPSG13_1P_core_behavioral_bm_bist.v`. Both switches are needed
for full binding. With only `--native-ihp`, LPU and KV retain their
default behavioral memories.

```bash
python3 -B uvm_tb/vcs/run.py --out "$out" --jobs 1 \
  --native-ihp "$views/RM_IHPSG13_1P_2048x64_c2_bm_bist.v" \
  --native-ihp-ecc "$views/RM_IHPSG13_1P_4096x8_c3_bm_bist.v" native_layer
python3 -B synth/dc_fm_openroad/native_ihp_audit.py "$out" "$views"
```

## Hierarchical DC checkpoint through MXM

The [first ten completed designs](native_dc_mxm_checkpoint.json)
are a partial checkpoint from the full cluster dependency graph.
DC X-2025.06-SP4 loaded the elaborated design, retained the memory
black box and reported 944 instances before remapping. The graph has
42 design specializations plus the SRAM definition. The launcher
compares the captured RTL and indirect includes with the requested
inputs before allowing a restart. It uses the same 100 ns structural
constraint and class.db as the standalone banks.

The [bottom-up pass](../synth/dc_fm_openroad/native_bottom_up.tcl)
compiles each specialization after its children, locks the mapped
children and writes per-design DDC and reference reports. The report
for the first matrix IMEM bank retains four macro references. One LPU
SECDED wrapper retains two and its parent MEM slice expands to 16.
The 16 × 16 MXM retains all 256 signed byte multiplier instances.
The reference checker validated these counts from the reports and
rejected an attempt to audit the incomplete run as a full cluster.

The initial ten reports include high-fanout warnings on head reduction,
the LPU MEM slice and MXM. The run used one CPU on node02 with an
18 GiB process address-space limit. It started on CPU 20, shared
CPU 61 with the other workflow during load changes and returned to
20. The per-design reports establish structural mapping only.
Full gate export, top-level Formality and physical timing have
independent completion criteria.

With the source-matched snapshot from the original native_cluster run,
set NATIVE_DDC to the absolute path of its elaborated DDC. Use a fresh
output directory. The final check requires the entire plan, a complete
mapping and post-map macro count. Use the standard LEC log and report
checks separately for the proof.

```bash
flow=synth/dc_fm_openroad
NATIVE_DDC="$dc/dc/elaborated.ddc" bash "$flow/run_native_banked_lec.sh" "$new" groq_native_cluster
python3 -B "$flow/native_dc_blocks.py" "$new" --first 10
python3 -B "$flow/native_dc_blocks.py" "$new"
```

## Single LPU and gate export check

The [first 20 gate exports](native_dc_lpu_export.json) match the original
hierarchical reference reports. The LPU has two MXMs, two MEMs, one each
of NIM, SXM, VXM and ICU, and a stream fabric. Its MEMs expand to
32 predictive SRAMs. Each MXM has 256 signed byte multipliers. A VXM
references 16 lanes plus one reduction. The DC report can wrap a large
area, count and attribute field across four lines. The checker now
rejects an unparsed child and explicitly checks the compute instances.

The bottom-up session exhausted its 18 GiB address-space cap while
selecting the eight-chip Dragonfly design, before mapping that design.
DC reported 16,244,808 KB allocated. The earlier 20 DDCs survived.
A separate session on node02 split the original elaboration into 42
designs and the RAM definition. It made port-only interfaces from
disposable in-memory copies of the 41 non-top designs. Port names and
directions were compared before and after removing the logic. The
interface preparation issued LBR-1, LINK-5 and UID-341 messages when
the child implementations were absent.

DC reloaded each of the 20 mapped DDCs separately with child interfaces
and wrote the actual implementation, including implicit DesignWare
modules. The [assembly checker](../synth/dc_fm_openroad/native_dc_assemble.py)
found 999 distinct module definitions in these exports. All direct
cross-design references and recursively expanded RAM counts matched
both sets of DC reports. Export messages include renamed nets,
unconnected outputs and continuous assignments. No interface DDC or
third-party library is distributed. The partial export check tests
the hierarchy and counts. Full logical equivalence is a separate step.

The first 20 original reports can be checked with
`python3 -B synth/dc_fm_openroad/native_dc_blocks.py "$new" --first 20`.
In the partition workspace containing plan.txt, pass `--partial` and
the name of the export directory to the assembly checker. Without
`--partial`, its first argument is a fresh output netlist path. That
mode requires all 42 implementations.

## SRAM subtrees from the cluster synthesis

DC X-2025.06-SP4 on rgsver (node02) exported the three memory
implementations below from the original full-depth cluster elaboration.
The [receipt](native_dc_memory_subtrees.json) records direct dependencies,
expanded instances and SHA-256 for the individual and reassembled gates.

| Root | Mapped designs | Verilog definitions including DesignWare | Expanded 2048 × 39 SRAMs |
|---|---:|---:|---:|
| `groq_native_imem` | 3 | 39 | 512 |
| `groq_native_params` | 3 | 3 | 80 |
| `groq_native_kv` | 5 | 12 | 64 |

The assembler traversed DC reference reports, checked direct instance
multiplicities against each Verilog body and assembled each dependency
closure twice. Both exports were byte-identical. KV includes four MEM
slices with eight dual-macro wrappers per slice. The SECDED implementation
came from the first 20 checkpoints. The three subtrees account for 656
macros. The matrix instruction store and eight LPUs account for the other
288 in the elaborated design. Only the SRAM primitive is supplied externally
for these subtrees.

DC used class.db with a 100 ns structural constraint. TIM-134 high fanout
estimates, VO-4 assigns and VO-11 unconnected nets occurred during the
partition runs. Timing through temporary interfaces is unsuitable for PPA.
The first 20 exports are retained from a job interrupted during the
subsequent Dragonfly compile. The separate real-LPU retry linked and then
stopped at the same DesignWare initialization log after 15 minutes without
new output. Neither attempt supplied an interconnect netlist. The second
session requested low effort, which DC replaced with medium (OPT-1303).
The next session started at the retire port. The long-running physical
synthesis and this DC session shared CPU 61 with one worker each.

The following entry point repeats just the memory export stages. It uses
the matching full elaboration and first 20 mapped checkpoints above.
The consolidated bash launcher was syntax-checked. The measurements used
individual stage launches and the committed assembly checker.

```bash
flow=synth/dc_fm_openroad
bash "$flow/run_native_dc_partitions.sh" "$RUN/memory_parts" "$dc" "$new"
```

`--subtree` limits the check to the named dependency closure. The cluster
root always requires complete assembly. These are structural checks.
Equivalence of a different standalone netlist cannot certify these exports.

## Hierarchy reuse before the ASAP7 technology map

The first full-cluster Yosys 0.53+81 process on node02 stopped in
TECHMAP with `std::bad_alloc` under a 14 GiB virtual-memory limit.
There was no mapped netlist or OpenROAD output from that attempt.
The original post-slang checkpoint and input digests survived.

The [recovery census](native_reuse_census.json) compares a second
elaboration representation against that exact checkpoint. The
[reduction script](../synth/dc_fm_openroad/native_rtlil_reuse.py)
shares module definitions only after matching bodies, attributes,
parameters and child types. It permits a one-to-one renaming of
declared private Yosys auto/procmux names. Each original definition is
checked against its representative again after serialization. This
reduced the file from 268,481,655 to 81,234,640 bytes and the definition
count from 4,903 to 192. The expanded hierarchy still has 5,845
instances below the root, including all 944 SRAM instances.

Yosys independently reloaded the reduced RTLIL. The complete expanded
statistics section matched, including 662,829 cells and 788,365 logical
memory bits before cleanup. After `opt_clean`, `check -assert` reported
zero problems. These numbers describe the synthesis input. Cell
mapping, equivalence and routed timing require separate checks.

```bash
flow=synth/dc_fm_openroad
bash "$flow/run_native_shared_map.sh" "$pr/native_cluster" "$RUN/reuse" census
```

The measurements used the same definition-reuse script and Yosys
commands in a run directory. The portable entry point was checked
with `bash -n`. Its optional `map` mode continues from the census in
the same invocation, saves intermediate RTLIL and targets a 2 ns
ABC delay. Use a fresh output directory. Both synthesis attempts
used one worker with a 14 GiB address-space cap. The initial worker
was moved from CPU 61 to 63 and paused for 56 seconds during shared
host paging. The retry used CPU 63 at reduced priority.

## Formality on the memory partitions

[Three RTL-to-gate comparisons](native_partition_lec.json) passed on
rgsver with Formality X-2025.06. Each implementation was rebuilt from
the complete assembly's partition exports and compared byte for byte
with its [previously audited subtree](native_dc_memory_subtrees.json).
The standalone DC results above overlap these checks and cannot be
added to this total.

| Root | Macros on each side | Passing | Unmatched compare points | Unmatched unread (ref / impl) |
|---|---:|---:|---:|---:|
| KV | 64 | 8,558 | 0 | 0 / 0 |
| Parameters | 80 | 5,784 | 0 | 0 / 0 |
| IMEM | 512 | 29,235 | 0 | 72 / 0 |
| Total | 656 | 43,577 | 0 | 72 / 0 |

Only instantiated SRAMs were black boxes. These checks cover the
surrounding logic and SRAM pins. They assume a common memory contract.
The VCS macro runs cover memory behavior separately. Formality reported
missing SVF file metadata in these partition sessions and 11 KV and 10
IMEM undriven implementation nets. The initial run left packed LUT and
slot ports unmatched. The passing flow maps every port bit to the
flattened index `row * width + bit` and requires zero unmatched compare
points and the exact black-box census for both designs.

Run after the partition export, with one new directory per comparison.
The recorded run used one worker on CPU 20 and an 8 GiB address-space
limit. The first two arguments following the destination identify the
original elaboration and the directory containing the partition plan.

```bash
for part in kv params imem; do
    FM_TOP=groq_native_$part bash synth/dc_fm_openroad/run_native_partition_fm.sh \
        "$RUN/lec_$part" "$elab" "$partitions" mapped0 mapped2 || exit 1
done
```

## Complete hierarchical DC export

**The first DC assembly is rejected.** The historical figures below
describe the file that failed the parent connectivity audit. Do not
use it for equivalence, implementation or performance measurement.
The matrix partition matched its black-box boundaries, then reported
924 unmatched reference and 496 unmatched implementation compare
points before verification. Inspection of the exported parent found
that all eight LPU instances were missing the `c2c_tx_valid_o` binding
and all eight PCS `tx_flit_valid_i` pins were tied to zero. The source
connects these pins per chip. The separately exported wire adapter
passed its own pin audit, which did not check its parent instances.

The [assembly guard](../synth/dc_fm_openroad/native_dc_channel.py)
now requires the adapter output bindings, distinct live bits and
same-chip valid, data, hop and opcode wiring. It rejected both retained
bad parent exports. A [new parent](#rebuilt-dc-interconnect) passed the structural checks.
Full equivalence remains open. The independent memory-subtree proofs, VCS RTL simulations
and the Yosys-based predictive ASAP7 flow do not use this parent.

The [assembly receipt](native_dc_cluster_mapped.json) records a
147,860,162-byte gate netlist for `groq_native_cluster` on rgsver.
DC X-2025.06-SP4 exported all 42 planned specializations. A wiring
adapter brings the total to 43 partition roots and 1,634 Verilog
definitions. Two assemblies, including the input to the cluster
Formality run, matched byte for byte.

| Expanded hierarchy | Count |
|---|---:|
| LPU / MXM slices / signed 8-bit multipliers | 8 / 16 / 4,096 |
| Native scratch register groups / Q12 lanes | 62 / 16 |
| Outer IMEM / parameters / KV macros | 512 / 80 / 64 |
| Matrix IMEM / LPU memory macros | 32 / 256 |
| Total external 2048 × 39 SRAM instances | 944 |

The original memory-limited attempts are documented above. The recovery
uses the first 20 completed exports, 21 separately mapped partitions
including the top, and one new interconnect compile. The last stage
targets only the existing native configuration with local fill,
snapshot and west eject disabled. It keeps each full LPU as `u_core`.
The adapter ties its 33,024 unused injection bits to zero. Its 130
observed stream bits include the east sink valid at [7][0] and west
readback valid and data at [6][15]. The generated sources were regenerated
and compared with the measured inputs. The independent gate auditor
checked all 72 port bindings and rejected seven mutations covering
constants, names, packed order, taps, extra logic and width.

The temporary DC interface used while mapping the parent retained one
disconnected DC constant source. Only the previously exported adapter
with the full LPU binding enters the final assembly. The assembler
checks reference counts, locked children, dependency order, reachability
and expanded counts. These checks do not establish functional equivalence.
Only SRAMs are external to the assembled design and the standard cell
library. The 100 ns class.db mapping uses temporary partition boundaries
and disables design-rule optimization. See the receipt for high-fanout,
Verilog writer, conversion and elaboration warnings. No physical timing
or area is inferred from this synthesis.

The 21-partition session used a single worker on CPU 61, then 62 and
20, with 11,693 MB reported by DC over 11,622 seconds. The final
interconnect session used CPU 20, 1,073 MB and 337 seconds. These are
individual session statistics. The consolidated script below has been
syntax-checked. The measurement used individual stages with retained
checkpoints and the same generated sources.

```bash
flow=synth/dc_fm_openroad
bash "$flow/run_native_dc_partitions.sh" "$partitions" "$elab" "$prior" cluster
FM_TOP=groq_native_cluster bash "$flow/run_native_partition_fm.sh" \
    "$RUN/cluster_lec" "$elab" "$partitions" mapped0 mapped1 mapped2
```

## Native coarse synthesis checkpoint

The [Yosys 0.53+81 checkpoint](native_coarse_map.json) preserves the
same 5,845 instances below the root, including 944 SRAMs and 4,096
signed multipliers. The first attempt with the shared hierarchy
stopped in constant folding. Slang emitted an init attribute for
the loop-local `int c` in the combinational lane selector. Every
iteration unconditionally assigns `c = 16*idx + j` before use.

The [index check](../synth/dc_fm_openroad/native_index_init.py)
requires the expected source lines, containing module, exact wire
declaration and full combinational adder driver. It removes just
that one 20-byte attribute in the physical synthesis input and
verifies that restoring it reproduces the original file. There is
no global stripping of register, memory or wire initializers.
The DC, Formality and VCS reference sources remain unchanged.

The retry reproduced the prior cleaned RTLIL byte for byte. It passed
the original failure and wrote a 49,748,966-byte `coarse.il` at the
boundary between the coarse and fine synthesis passes. All three
hierarchy counts were expanded independently from the saved RTLIL.
This is a structural checkpoint before standard-cell mapping. Run
`run_native_shared_map.sh` in `map` mode as above to reproduce it.

## Aligned reads after memory expansion

The first fine synthesis attempt hit `std::bad_alloc` in TECHMAP at a
14 GiB address-space limit. Yosys was paused for 68 and 58 seconds
during shared-host paging. The [recovery](native_table_map.json)
resumed from the exact coarse file, ran memory expansion and saved a
new checkpoint before technology mapping. Its zero generic memories
mean these arrays were lowered to logic. There are still 944 dedicated
SRAM instances. The register scratch rows remain separate from SRAM.

The [lowering pass](../synth/dc_fm_openroad/native_table_lower.py)
recognizes a signed shift address with a fixed zero sign and 7 to 10
low zero bits. It builds one mux input per possible index. Bits outside
the operand keep their original undefined value. The top had 194
candidates at the earlier coarse checkpoint. After optimization, 162
top-level shifts fit the exact pattern and 27 were left unchanged.
In the expanded design the shiftx count fell from 350 to 188. The
bmux count increased from 831 to 993. Both Yosys checks reported zero
problems and the expanded cell count stayed at 431,123.

The pass decoded every table into source-bit identities, including
36,192 undefined bits among 73,216 bit positions at 2,456 addresses.
An [independent probe](../synth/dc_fm_openroad/native_table_probe.py)
reread the original and modified cells and checked selector and result
connections. Yosys expanded the actual tables with bmuxmap. Icarus
compared 4,896 simultaneous output bits with variable part-selects
using four-state equality over all 32 binary control codes. The 16
data patterns encode each input bit's identity and include all zero
and all one. This isolates selector behavior. It does not prove
whole-netlist equivalence or timing.

```bash
bash synth/dc_fm_openroad/run_native_table_map.sh "$mapped/native_cluster" "$RUN/aligned"
```

The first argument is the directory with the recorded coarse checkpoint.
The consolidated launcher was syntax-checked. The measured run used
the same two Python files and tool commands in two sequential jobs
on CPU 63. Both jobs used a 14 GiB virtual-memory limit and one worker.

## Register-file and arithmetic leaf proofs

[Seven additional comparisons](native_leaf_lec.json) on node02 used the
exact gate bodies from the complete class.db export. The checker matches
the gate SHA-256 against the assembly manifest and requires a dependency
leaf. All seven returned Verification SUCCEEDED with zero unmatched compare
points and zero instantiated black boxes. Each implementation is counted
once regardless of the number of instances.

| Design | Instances | Passing points | Unmatched unread reference | Undriven gate nets |
|---|---:|---:|---:|---:|
| Register rows, W=32 | 50 | 8,704 | 0 | 0 |
| Register rows, W=8 | 12 | 2,176 | 0 | 0 |
| Q12 exponent | 16 | 64 | 0 | 66 |
| Q12 square root | 1 | 633 | 336 | 43 |
| Q12 divide | 16 | 762 | 64 | 68 |
| Q12 VXM lane | 16 | 359 | 0 | 100 |
| SXM, 32-bit elements, 512-bit stream | 1 | 9,730 | 0 | 8 |
| Total | 112 | 22,428 | 400 | 285 |

The SXM proof drove the full interface, including the transpose address.
In the native parent that address is tied to zero. An initial outer match
reported 480 implementation-only constant DFFs at column 8 in rows 1–15
of the transpose buffer. The same match left 1,024 matrix outputs
unpaired due to packed port flattening. That outer attempt was stopped
and contributes zero passing points to this table.

Formality X-2025.06 reported missing SVF file metadata. The W=8 and SXM
references used the parameter overrides in the Tcl script. These
design-level proofs do not check the parent connections.

Two flat cluster comparisons using the same gate SHA-256 reached
address-space limits of 21 GiB with all 22 SVFs and 24 GiB with 20
child SVFs. The latter finished guidance processing before the memory
failure. The second mode is selectable with `NATIVE_FM_SVF=leaves`.
The only instantiated black boxes in the full pre-match reports were
944 SRAMs on each side. The first matrix partition attempt was stopped
because only one side recognized the specialized boundary. An explicit
symmetric boundary counted 656 SRAMs and one matrix service per side
but reached its 22 GiB limit during matching. None of these attempts
establishes full cluster equivalence.

The leaf sessions used CPU 20 and an 8 GiB address-space limit. The
consolidated launcher below was syntax-checked. The measured run used
the same Tcl and individual gate, SVF and RTL files from the assembly.

```bash
bash synth/dc_fm_openroad/run_native_leaf_fm.sh "$RUN/leaf_fm" "$elab" "$partitions" mapped2
```

## Complete ASAP7 gate map

The [gate inventory](native_asap7_gates.json) covers the complete
`groq_native_cluster` hierarchy on node02. Yosys 0.53+81 and ABC mapped
18 groups against ASAP7 RVT TT with a 2,000 ps ABC target. The assembled
552,607,145-byte Verilog file contains 192 logic module definitions.
Expanding the hierarchy gives **15,323,298 standard cells** and
**944 fakeram7_2048x39 instances**. These counts precede placement,
tie-cell insertion, buffering and clock-tree synthesis. The target is a
mapper input. It gives no measured clock frequency.

The run started from the checked aligned table checkpoint above. A
partial techmap deferred division, ALU and multiply-accumulate cells.
Mapping all top-level dividers together exceeded the 14 GiB process
address-space limit. All 32 signed 64-bit divisions by 2,130,706,432
now use separate instances of one identical definition. Re-expanding
the calls reproduced the original RTLIL byte for byte. This raises the
expanded instance count below the root from 5,845 to 5,877 including
SRAMs, without sharing an arithmetic unit across cycles.

The first eight definitions in g00 completed with default ABC. The
default g01 ABC run was stopped after an hour without a mapped result.
The retry reused the hash-checked flop checkpoint and ran ABC with
`-fast` for g01 through g17. All groups ran sequentially on one pinned
CPU at a time (63, then 21), with one library thread and a 14 GiB
per-process limit. The flow uses the explicit sequential-cell map and
`setundef -zero`. There were 190 ABC messages about multi-output gates
and six about combinational networks. Yosys reported zero problems
at the input and output checks of every group.

The assembler verifies all six file hashes per group, all port
declarations including those at partition boundaries, child names and
types, emitted cell multiplicities, reachability and absence of
unmapped cells. A separate Verilog traversal recovered all 944 SRAMs.
The first audit missed a final port when splitting RTLIL on a newline.
Retaining that newline allowed the same port comparison to pass on the
unchanged mapped groups. This is a structural audit. The class.db
Formality proofs and the RTL replay do not establish functional
equivalence of the ASAP7 gate netlist.

For a fresh replay, use the aligned directory from the previous stage.
The launcher combines the measured steps and regenerates the flop
checkpoint instead of depending on any failed run's artifacts.

```bash
bash synth/dc_fm_openroad/run_native_gate_map.sh "$RUN/aligned" "$RUN/gates"
(cd "$RUN/gates" && sha256sum -c map.sha256)
```

## Hierarchical storage floorplans

OpenROAD v2.0-17598-ga008522d8 read the TT and SS libraries on node02.
The full 15.32 M-cell import hit the 20 GiB container limit before a
floorplan was saved. Docker recorded an OOM and exit 137. There are no
full-cluster routed metrics from this run. The [breakdown by child
instance](native_storage_floorplan.json) identifies 11,100,025 cells
under the matrix engine alone. All physical runs here used CPU 21 and
one thread per process.

The extraction script checks the full netlist hash and standard-cell
counts by master before copying each self-contained subtree. Only the
root module identifier changes. It checks each original header by
reversing the edit and re-counts all macros in the emitted Verilog.

| Subtree | Standard cells before ties | ASAP7 SRAMs |
|---|---:|---:|
| IMEM | 35,956 | 512 |
| CFG and LUTs | 2,537 | 80 |
| Historical KV | 59,219 | 64 |

The IMEM run used a 16 GiB container. The first database retained eight
local ground nets with 192 loads each and one ICU power net with 952
loads. The original routine visited only top-level literals. After
stopping that placement, we converted every hierarchical literal into
individual physical ties. A readback test verified polarity and
one-to-one drivers on all 2,488 affected pins.

A new 2,291.76 × 2,214 µm floorplan contains all 8 × 16 × 4 macros,
fixed, inside the core, with no pairwise overlap. The independent
[OpenDB check](../synth/dc_fm_openroad/native_imem_floorplan.tcl)
inspects every write-data pin. Each of the 1,536 padding pins has
a distinct TIELO. Together with 53 top-level low loads and 952 high
loads there are 2,541 physical tie cells. This checker passes on the
corrected database and rejects the original one. These numbers cover
the saved macro floorplan only.

Use a new output directory for each mode. The full command reproduces
the attempted configuration and requires more memory to go further.
The storage command also accepts `params` and `kv`. Run the checker
inside the same OpenROAD environment with the IMEM directory mounted
read-only at `/base`.

```bash
flow=synth/dc_fm_openroad
OR_NATIVE_MEMORY=20g bash "$flow/run_asap7_7nm_signoff.sh" "$RUN/full" native_cluster_mapped "$RUN/gates"
OR_NATIVE_MEMORY=16g bash "$flow/run_asap7_7nm_signoff.sh" "$RUN/imem" native_storage_mapped "$RUN/gates" imem
openroad -no_init -exit "$flow/native_imem_floorplan.tcl"
```

## Compact IMEM global route

OpenROAD v2.0-17598-ga008522d8 completed CTS and global routing for the
full-depth IMEM extracted from the assembled ASAP7 cluster on node02.
The [measurements and file hashes](native_imem_grt.json) refer only to
this 512-macro subtree. Estimated routing parasitics give the following
worst slack and path counts at 2.00 ns with 200 ps I/O delays.

| Standard-cell corner | Setup (ps) | Hold (ps) | Nonpositive setup paths | Nonpositive hold paths |
|---|---:|---:|---:|---:|
| TT | −3,112.2170 | −1,608.7848 | 8,000 | 26,008 |
| SS | −4,623.5381 | −2,272.3320 | 8,264 | 26,008 |

Both worst setup paths end at `fault_o`. Both worst hold paths start at
`data_i[1]` and reach bank 2, page 3, width lane 0. The run reports
1,137 slew and one capacitance violation. The
[pin checker](../synth/dc_fm_openroad/native_imem_pins.py) matched all
1,536 unconstrained endpoints to individually driven zero padding
in the routed netlist. The other 18,432 write pins are live data lanes.
The SRAM timing tables are identical between corners. This diagnostic
includes design and clock-net repair but no post-CTS setup or hold
repair. Timing, detailed routing, DRC and full-cluster closure remain open.

The compact floorplan groups the 16 pages of each 39-bit lane in a
4 × 4 array. All eight slots fit in 1,720.44 × 1,452.60 µm. The new
floorplan and placement reweight schedule together reduced the number
of long wires seen by repair from 17,337 to 6,471 and inserted buffers
from 71,973 to 23,108. The earlier layout and compact layout hit 16
and 18 GiB container limits respectively after sizing. The isolated
detailed placement attempt hit 22 GiB and was released before further
work. No SRAMs, words or port widths were reduced.

The [sparse row legalizer](../synth/dc_fm_openroad/native_sparse_imem.py)
runs outside OpenROAD between database checkpoints. It uses free
intervals for a single-height ASAP7 grid with no additional regions or
blockages. An independent occupancy sweep checks row alignment,
orientation, unchanged masters, fixed macro boxes, core containment and
overlaps on the exported OpenDB geometry. The two checks covered 61,605
and 62,727 standard cells. This is a custom legality check. The stock
OpenROAD detailed placer and its placement checker did not complete on
this layout. CTS saw 1,496 sinks and created 610 clock nets. Global
wirelength was 7,204,989 µm, with 0/0/0 horizontal, vertical and total
overflow.

All stages used CPU 21, one thread per process. Starting from the
sized checkpoint, a second run through CTS reproduced every row and
instance record at all three stages. The first bytewise SDC comparison
stopped on the generated time comment. Only that one comment differed
in each of the three files. The route was measured once.

```bash
flow=synth/dc_fm_openroad
IMEM_STOP_AT_SIZED=1 OR_NATIVE_MEMORY=18g bash "$flow/run_asap7_7nm_signoff.sh" \
    "$RUN/compact" native_storage_mapped "$RUN/gates" imem
bash "$flow/run_native_imem_sparse.sh" "$RUN/compact/native_imem" "$RUN/sparse"
```

## Rebuilt DC interconnect

The [replacement hierarchy](native_dc_reassembled.json) contains
1,634 Verilog definitions and 944 SRAM instances. The parent now
connects all eight LPU transmit enables and 128-bit payloads to the
correct PCS instances. Rebuilding changed the Dragonfly parent and
only the date comment in the link adapter. The other 41 partition
exports have identical hashes. The rejected assembly remains in the
[historical record](#complete-hierarchical-dc-export).

DC mapped the parent using a truly empty temporary interface. Removing
the last internal logic-zero cell changed the parent mapping. The
previously exported adapter with its real child remains in the
assembly. The new check covers 2,304 live adapter output bits and
768 timestamp and CRC replay registers. The first check stopped after
DC completed because it required all four destination bits. In
`groq_dragonfly_8chip_cluster.sv`, routing consumes only bits 2 through
0. The revised checker requires those exact three wires and the explicit
unused net at bit 3. A separate audit of the unchanged export passed.
Both old parent files and ten mutations of the new export were rejected.

On node02 the replacement DC X-2025.06-SP4 session took 8,621 seconds on
CPU 20 and reported 1,057 MB. Its 14 warnings include high fanout and
Verilog export diagnostics. The writer created 9,776 unconnected nets.
DC also flagged 12,458 potential issues (LINT-99). The focused check
does not clear those diagnostics. The 100 ns class.db run is a
structural synthesis experiment. Neither cluster equivalence nor
physical timing follows from the channel check.

The partition launcher now uses the corrected interface. The channel
audit runs in the assembler. Replay the negative tests on the exported
parent alone with the following command.

```bash
python3 -B synth/dc_fm_openroad/native_dc_channel_test.py \
    "$partitions/mapped1/verilog/groq_dragonfly_8chip_cluster_0_0_0.v"
```

## Matrix shell equivalence

[Formality X-2025.06](native_matrix_lec.json) verified the repaired
`groq_linear32_P_PROGRAM1` shell against the class.db hierarchy. It
proved all 46,333 matched points, including 16,176 black-box pins,
1,066 primary outputs and 29,091 register points. There were zero
failing or unmatched compare points. The final table separately lists
13,115 constant and 2,164 unread registers outside that denominator.

This experiment checks the Dragonfly and PCS logic, the eight kernel
IMEM banks, retirement, DMA and reduction around the LPUs. The proof
uses the [factored RTL](../synth/dc_fm_openroad/native_dc_link.py).
Each side has the same eight LPU link black boxes and 32 SRAMs. Their
instance names and the packed port order are checked before accepting
a result. The kernel RAM inputs are observable. Their stored contents
and the logic inside each LPU are outside the shell proof.

The SVFs came from the repaired interconnect, retirement, matrix and
linear stages. Formality accepted 160 guidance commands and rejected
35. The matching report lists 348 unmatched unread reference objects.
FM-399 flagged 130 undriven implementation nets. The run used one core
on node02 (CPU 20), a 12 GiB address-space limit and 2,347 MB reported
by the tool over 818 seconds. A fresh preparation with the consolidated
launcher reproduced both cut inputs from the raw DC exports. Use a new
output directory per run. Set `NATIVE_PREPARE_ONLY=1` to stop before FM.

```bash
flow=synth/dc_fm_openroad
bash "$flow/run_native_matrix_fm.sh" "$RUN/matrix" "$elab" "$partitions" mat mapped0 mapped1 mapped2
bash "$flow/run_native_matrix_fm.sh" "$RUN/lpu" "$elab" "$partitions" lpu mapped0 mapped1 mapped2
```

## KV global route and gate replay

The [64-macro experiment](native_kv_grt.json) exposed a lost payload path
at the OpenROAD Verilog import boundary. The extracted Yosys SECDED
encoder contains `assign codeword_out[63:0] = data_in`. The ports on
opposite sides of that assignment are connected in the source. Immediately
after `link_design`, **zero of the 512 top-level data inputs had loads**.
All 2,496 SRAM write data pins appeared in the first route's unconstrained
endpoint report. We reject that route even though it had zero overflow.

[The import adapter](../synth/dc_fm_openroad/native_kv_import.py) replaces
that one assignment with 64 identity buffers per encoder. Reversing the
rewrite must recover every byte of the extracted file. Across eight
encoders, the input to physical design now contains 59,731 standard
cells and 64 SRAMs. The original 59,219-cell extraction is retained
separately. A second import found 512 connected data inputs with 2,568
loads. The full cluster map has not been requalified for this import
issue. Do not transfer this subtree result to other SECDED instances.

OpenROAD v2.0-17598-ga008522d8 ran on CPU 20 of node02 with a 12 GiB
container limit. The 853.2 × 918.0 µm floorplan reached CTS with 6,348
sinks. The run attempted setup repair on 141 of 565 endpoints, inserted
15,951 hold buffers and completed global routing. Total wire length was
2,487,440 µm with 0/0/0 overflow. Timing and slew still fail at 2 ns.

| Standard cells | Setup WNS (ps) | Hold WNS (ps) | Nonpositive max / min paths |
|---|---:|---:|---:|
| TT | −2,543.0430 | −29.7286 | 517 / 154 |
| SS | −4,120.9053 | −86.3345 | 567 / 105 |

The SRAMs use the same predictive timing table in both runs of STA.
Estimated global-route parasitics give 426 slew and zero capacitance
violations. The [post-route check](../synth/dc_fm_openroad/native_kv_pins.py)
traces the 512 payload feeds and classifies all 448 constant SRAM pins
as 256 address bits and 192 write-data bits with independent low ties.
The other 608 unconstrained endpoints are register D pins, 19 in each
of 32 wrappers. They remain open. The check rejected the first route,
two rewiring errors, a routed payload alias and a misclassified pin.

VCS X-2025.06-SP1 read the routed Verilog, original ASAP7 standard cells
including the sequential UDPs and the functional SRAM model. Walking ones,
walking zeros and deterministic mixed words covered all 512 physical rows,
including layer addresses outside the five model blocks. All 1,536 reads
matched the 1,536 writes, or 786,432 payload bits. A deliberate bit flip
failed at row 0. VCS reported 432 TFIPC warnings for clock-load cells
with unused outputs. This is functional gate simulation without SDF.
Detailed routing, extraction and complete timing coverage remain open.

```bash
flow=synth/dc_fm_openroad
OR_NATIVE_MEMORY=12g OR_NATIVE_PERIOD_NS=2.00 bash "$flow/run_asap7_7nm_signoff.sh" \
    "$RUN/kv_route" native_storage_mapped "$RUN/gates" kv
bash uvm_tb/vcs/native_sram/run_gate.sh kv "$RUN/kv_route/native_kv" "$RUN/kv_gate"
```

## IMEM gate replay

[The IMEM gate test](native_imem_gate.json) writes all 262,144 physical
slots and checks the payload at the 1,152-bit issue interface. It
programs a two-cycle NOP delay before each of 15 page crossings, stalls
once every 256 rows, checks drain sidebands and terminates with HALT.
The VCS X-2025.06-SP1 results depend on the delay model.

| Same OpenROAD export | Observed result |
|---|---|
| Default cell delays, no SDF | Failed at row 2,048, slot 6, immediately after the first page crossing |
| `+delay_mode_unit`, no SDF | All 32,768 rows and 262,144 slot payloads matched. Flipping bit 0 failed at row 0, slot 0 |

A focused three-way comparison through row 2,062 found the expected
word on the RTL and pre-placement gates at the first divergence. The
routed version issued the preceding delay word again. Only in a
diagnostic copy, connecting all 1,496 clock pins to the root clock
eliminated that divergence. A trace on the original CTS nets showed
timer 6 changing from 2 to 3 during the clock event. This is evidence
of event ordering sensitivity. The unit-delay pass uses the original
routed gates and standard-cell models. It establishes neither the
correctness of the default simulation nor physical setup and hold.
Both builds emitted 271 TFIPC warnings at clock-load cells.

```bash
testbench=uvm_tb/vcs/native_sram/run_gate.sh
bash "$testbench" imem "$RUN/imem_grt" "$RUN/issue_unit"
# Diagnostic reproduction of the failure. Expect a nonzero exit.
NATIVE_IMEM_DELAY=default bash "$testbench" imem "$RUN/imem_grt" "$RUN/issue_default"
```

## Hierarchical parameter gate replay

The [80-macro CFG and LUT subsystem](native_cfg_hier_grt.json) came
from the full cluster gate map. The input has 2,537 standard cells and
three logic definitions. Its eight stripe and sixteen replica hierarchies
already contained the 560 physical low ties before floorplanning.
OpenROAD placed the macros on a 1,013.04 × 918.0 µm die and built a tree
with 88 clock sinks. The normal repair pass found 3,013 hold endpoints
and stopped at the buffer limit (9,057 insertions, RSZ-0060).

The diagnostic used the saved database **before** either setup or hold
repair. It preserved the hierarchy's physical tie drivers. The resulting
global route has 1,615,071 µm of wire, zero overflow, 140 slew and zero
capacitance violations. All 560 unconstrained endpoints are distinct
write-padding pins driven by separate TIELO cells. The same check still
passes the earlier independently mapped flat parameter block.

| Standard cells at 2 ns | Setup WNS (ps) | Hold WNS (ps) | Nonpositive max / min paths |
|---|---:|---:|---:|
| TT | −312.9608 | −887.4766 | 271 / 3,050 |
| SS | −798.9332 | −1,226.0160 | 1,024 / 3,406 |

OpenROAD v2.0-17598-ga008522d8 ran on CPU 20 of node02 with 12 GiB for
the initial run and 14 GiB for the diagnostic. Both standard-cell corners
share the same predictive SRAM timing table. VCS X-2025.06-SP1 verified
3,072 lines, 16,400 LUT values and 17,480 DMA beat observations including
repeated beat seven on the routed logic, without SDF. The same testbench
also checks an independent single 32K-word bank. The 512-macro issue
interface has its own [gate replay](#imem-gate-replay).

```bash
flow=synth/dc_fm_openroad
# The measured repair attempt exited nonzero after saving post_cts.odb.
OR_NATIVE_MEMORY=12g OR_NATIVE_PERIOD_NS=2.00 bash "$flow/run_asap7_7nm_signoff.sh" \
    "$RUN/cfg" native_storage_mapped "$RUN/gates" params
# Run separately from the saved, pre-repair checkpoint.
bash "$flow/native_route_checkpoint.sh" "$RUN/cfg/native_params" "$RUN/cfg_diag"
bash uvm_tb/vcs/native_sram/run_gate.sh params "$RUN/cfg_diag" "$RUN/cfg_gls"
```

## Outer comparison boundary

The [outer preparation check](native_outer_boundary.json) verified
769 named instances on **each** side of the comparison. These include
656 SRAMs, 112 instances of the seven previously proved logic leaf
types, and the matrix shell. The 288 other SRAMs are below that shell.
The [report checker](../synth/dc_fm_openroad/native_outer_boxes.py)
requires exact instance types and paths. It rejected five changes to
the macro, row file, arithmetic and matrix entries.

The consolidated launcher rebuilds all 944 SRAM instances from the DC
exports, rechecks the leaf results, then regenerates the outer
comparison. The resulting implementation matches the original
outer input byte for byte even after the PCS repair because that
repair is below the matrix boundary. A fresh preparation reproduced
the two RTL trees, gate inputs and both guidance lists on node02.

The storage-guided run matched 86,765 compare points and 43,477
inputs and black-box outputs with zero unmatched in those categories.
It reported 128 unmatched unread reference objects. Matching checks
which objects correspond. **The outer proof and full-cluster LEC
remain open.** The run with top guidance adds the root SVF while
retaining the ten storage guidance files and the same proof boundary.
Both runs use CPU 20 at different times. No points are waived.

```bash
flow=synth/dc_fm_openroad
# Run the leaf checks before using their results at this boundary.
bash "$flow/run_native_leaf_fm.sh" "$RUN/leaves" "$elab" "$partitions" mapped2
# NATIVE_PREPARE_ONLY=1 stops after the input checks.
# NATIVE_OUTER_SVF=storage selects the ten-file variant.
bash "$flow/run_native_outer_fm.sh" "$RUN/outer" "$elab" "$partitions" \
    "$RUN/leaves" "$RUN/leaves" mapped0 mapped1 mapped2
```

## Cluster import feedthroughs

The KV failure prompted a check of the complete 18-group ASAP7 map.
One SECDED definition serves eight KV encoders and 64 LPU encoders.
The [import adapter](../synth/dc_fm_openroad/native_cluster_import.py)
replaces direct input-to-output aliases with noninverting BUFx2 cells
in a separate physical input file. It also covers the DMA payload
and two PCS receive metadata implementations. Only KV had a measured
loss of 512 inputs in the earlier run. This change guards the other
instances against the same potential loss.

| Definition | Instances | Paths checked per definition | Expanded buffers |
|---|---:|---:|---:|
| SECDED data and valid | 72 | 65 | 4,680 |
| DMA payload to three buses | 1 | 384 | 384 |
| PCS receive fields, chip 0 | 1 | 16 | 16 |
| PCS receive fields, chips 1–7 | 7 | 16 | 112 |
| Total | 81 | 481 | 5,192 |

The importer checks both the original SHA-256 and the reversibility
of every edit. A separate pin map specifies the intended bit ordering.
Recounting all cell masters gives 15,328,490 standard cells and 944 SRAMs.
The source map still contains 15,323,298 standard cells. Two preparations
produced identical files. [Measured checks](native_cluster_import.json)
include the hashes and the four isolated imports with TT/SS libraries.
OpenROAD checked each buffer master and the actual A and Y nets against
the corresponding block terminals. Twenty deliberate input, output,
deletion, duplication and cell-type errors failed the Python checks.

The check covers the direct input-to-output aliases in these four
definitions. Output-to-output aliases and whole-cluster connectivity
after flattening remain outside its scope. Neither timing nor routing
is inferred from a leaf import. Full placement still requires a larger
memory budget or a hierarchical implementation.

```bash
flow=synth/dc_fm_openroad
# Keep all 18 mapped groups with the checked map.
bash "$flow/run_asap7_7nm_signoff.sh" "$RUN/probes" native_cluster_import "$RUN/gates"
python3 -B "$flow/test_native_cluster_import.py" "$RUN/probes/native_cluster"
# native_cluster_mapped also runs these import checks before full P&R.
```

## Server replay audit

Python 3.8.8 on node02 lacks Path.is_relative_to. The
[archive verifier](../uvm_tb/vcs/audit_snapshot.py) now compares the
resolved folder and its parents to the resolved archive root.
All five unit tests passed, including rejection of an external
symlink and a sibling with the same path prefix.

The verifier also reread the 18 original simulation logs for the
[banked regression](native_regression_measured.json) against manifests
at `ac78643`. It found 11 clean positives and seven expected injections
with matching simulator commands, seeds, scoreboards and fatal tags.
These are the same 18 invocations, including both native SRAM profiles.
The separate [48-suite archive](REGRESSION_4AB2E8C.md) came from a
different host.

```bash
python3 -B uvm_tb/vcs/test_audit_snapshot.py
```

## Outer proof diagnostic

[The point inventory](native_fm_timeout.json) accounts for all 86,765
matched pairs from the eleven-SVF run. **Formality X-2025.06 returned
INCONCLUSIVE.** It proved 41,334, failed zero, aborted 1,474 as too
complex and left 43,957 unverified. It separately listed 1,040
constant registers and 112 unread objects under Not Compared. Matching
found no unmatched compare points or primary inputs and black-box
outputs. There were 128 unmatched unread reference objects.

All 1,474 aborted points were `data_i` pins on A, Down, FF or QKV
register files. Their row index selects the 16-word half of
`matrix_words` in [the RTL](../rtl/groq_native_cluster.sv#L417-L474).
Lanes 21 and 22 each account for 736 pins. Lane 16 accounts for
two more, bit 18 on FF row file 1 and QKV row file 1. Another 22,078
pins in this 23,552-pin group were unverified. These positions share
a path through the matrix rescale expression. The report does not
identify the arithmetic operation responsible or establish an error.

On node02, CPU 20, the tool used 20,725 MB peak under a 24 GiB address
space cap. It spent 8,236 seconds including the two one-hour limits
on match and verify and checkpoint I/O. The explicit match timed out.
The verify command completed matching and ran out of time in the SAT
solver. The early unmatched report predates the completed match.
The matching counts above are from the log. The separate restore on
CPU 21 recovered all counts, with no unmatched points in its report
and no user exclusions or point selection.

The tool accepted 1,696 guidance commands and rejected 360, including
66 multipliers. It printed 33 checksum-file warnings across 11 SVF
paths. The external SHA-256 input checks passed. It reported 64
reference and 7,330 implementation undriven nets. FMR_ELAB-147
flagged three accesses to `kv_len` and `kv_next` at RTL lines 344,
346 and 349. The three-bit layer field can encode 5–7. The error
flag detects invalid layers, but indexing must still be guarded for
malformed programs. These diagnostics are open.

The [inventory checker](../synth/dc_fm_openroad/native_fm_inventory.py)
requires disjoint point pairs on both sides and reconciles the count
of each class with the tool summary. It rejected duplicated references,
duplicated implementations, a missing pair, an out-of-range row bit and
a wrong design name. It only processes inconclusive runs. A successful
analysis command cannot serve as an LEC pass.

```bash
flow=synth/dc_fm_openroad
# The diagnostic exits nonzero on the recorded timeout.
NATIVE_OUTER_PROFILE=diagnostic bash "$flow/run_native_outer_fm.sh" \
    "$RUN/diag" "$elab" "$partitions" "$RUN/leaves" "$RUN/leaves" mapped0 mapped1 mapped2
# Run separately after a completed inconclusive verification with all four reports.
python3 -B "$flow/native_fm_inventory.py" "$RUN/diag"
```

## Matrix writeback proof boundary

The first [high-effort restore](native_outer_restore.json) preserved
all 41,334 passing pairs from the earlier diagnostic. The 1,474
complexity aborts went back into the work queue. No new pair passed
in 90 minutes. The second session left 45,431 unverified.

The [staged comparison](native_writeback_fm.json) adds hard cutpoints
on both copies of the 1,024-bit `matrix_words` bus in the same DC
implementation. Each cutpoint is a separate proof obligation. Its
downstream users must work for arbitrary values at that boundary.
There are no cutpoint black boxes. Both sides retained the same 769
storage, matrix and leaf instances. The first phase selected exactly
the original points. The final phase cleared that selection, retained
no exclusions and checked the full 87,789-point set.

| Formality X-2025.06, node02 | Passing | Failing | Aborted | Unverified |
|---|---:|---:|---:|---:|
| Priority phase, original 86,765 | 34,083 | 0 | 3,034 | 49,648 |
| Complete scope including bus, 87,789 | 83,759 | 0 | 0 | 4,030 |

**Both phases were inconclusive.** The final passing set contains
all 195 ports and every one of the 23,552 A, Down, FF and QKV row
data input pins. The 4,030 remaining points include all 1,024 bits
of the arithmetic result, 2,001 register points, 944 divider numerator
bits, 59 square-root radicand bits and `addr_in[0]` at LUT replicas
8 and 9. The remaining two addresses concern logic feeding the
previously verified parameter subtree. Compare-point results from
different runs are never added.

This run used the ten storage SVFs, CPU 21 and a 22 GiB address
space limit. Peak memory was 13,806 MB over 6,666 seconds. Phase
limits were 32 and 55 minutes. The launcher and
[report checker](../synth/dc_fm_openroad/native_writeback.py) both
return nonzero for incomplete verification. The checker rejected
six damaged copies covering the cutpoints, priority selection, final
selection, exclusions, pair list and summary.

```bash
flow=synth/dc_fm_openroad
export NATIVE_OUTER_BASE="$(realpath "$RUN/diag")"
# Use the uncut diagnostic directory described above. Keep its inputs.
NATIVE_OUTER_PROFILE=writeback NATIVE_OUTER_SVF=storage \
    bash "$flow/run_native_outer_fm.sh" "$RUN/cuts" "$elab" "$partitions" \
    "$RUN/leaves" "$RUN/leaves" mapped0 mapped1 mapped2
# Run these separately on the completed reports, including timeouts.
python3 -B "$flow/native_writeback.py" "$RUN/cuts"
python3 -B "$flow/test_native_writeback.py" "$RUN/cuts" "$RUN/cut_negative"
```

## Top guidance and writeback

With all eleven guidance files and a longer matching budget, Formality
accepted 1,762 of 2,056 guidance commands, including all 130 multiplier
commands. Two share and 292 uniquify commands were rejected. See the
[per-stage measurements](native_writeback_top_fm.json), the
[ten-file trial](#matrix-writeback-proof-boundary) and the
[original timeout](#outer-proof-diagnostic).

**The priority phase succeeded for all 86,765 selected points.** Those
points include all row-file data inputs, divider inputs and LUT addresses.
The 1,024 matrix result bits were independent variables for downstream
verification. The priority phase did not verify their sources.

**The unrestricted result was INCONCLUSIVE.** After removing the
selection, 82,157 points passed, none failed or aborted and exactly
`matrix_words[1023:0]` remained unverified. Two groups of 2,304
registers left the comparison. Each of the 32 KV SRAM wrappers has
72-bit `spare_word` and `asap7_spare_rd_q` registers. The KV instance
[ties repair enable low](../rtl/groq_native_kv.sv#L34). Each of these
4,608 reference and implementation pairs was DFF0 and passed in the
priority phase. The final constant register count increased from
1,040 to 5,648. The other 82,157 pairs were unchanged.

The checker validates this exact set difference only for the
inconclusive report and keeps a nonzero exit status. Nine negative
controls caught damaged reports including a changed DFF type, constant
count and result. The three KV indexing warnings remain open. This
run used one thread on CPU 21, node02, with a 25 GiB address space
limit, 20,931 MB peak and 8,417 seconds elapsed. Use the
[writeback commands](#matrix-writeback-proof-boundary) with
`NATIVE_OUTER_SVF=top` and fresh output directories to replay it.

## Arithmetic cutpoint proof

**Formality X-2025.06 returned SUCCEEDED for 93,933 of 93,933 points**
in the outer `groq_native_cluster` comparison on node02. The [full
inventory](native_arithmetic_fm.json) includes every original pair and
every cut source. This supersedes the [unresolved writeback
diagnostic](#top-guidance-and-writeback) for this boundary.

| Obligations | Passed |
|---|---:|
| Original black-box input pins | 70,201 |
| Original DFFs, including 4,608 DFF0 pairs | 16,369 |
| Original output ports | 195 |
| First and second signed product results, 32 × 64 each | 4,096 |
| Both quotient branches, 32 × 32 each | 2,048 |
| Matrix result bus | 1,024 |

The [dequant function](../rtl/groq_native_cluster.sv#L144) multiplies
three signed inputs, rounds the magnitude and restores the sign. The
[generator](../synth/dc_fm_openroad/native_arithmetic.py) checks the
first product against the next multiplier input and enumerates every
used output bit of 64 multipliers and 64 dividers. The second product
retains the low 64 bits and each quotient retains the low 32 bits.
The [Tcl profile](../synth/dc_fm_openroad/native_arithmetic.tcl) looks
up the RTL and implementation nets from each operator pin and matches
them without inversion. A single unrestricted verify checked the
downstream logic **and** all 7,168 sources. No point selection or
explicit exclusion was active. There were zero failed, aborted,
unverified or unmatched comparison points.

The same 769 instances on each side form the boundary, comprising 656
SRAMs, 112 instances of seven separately checked logic types and one
[matrix engine](#matrix-shell-equivalence). The LPU internals have
their own proof obligation. This result applies to the DC `class.db`
implementation and the reported Synopsys Auto Setup assumptions.
It does not check the ASAP7 mapping, SRAM internals or timing.
Formality lists 1,040 constant and 112 unread registers outside
comparison, plus 128 unmatched reference unread points at match.
All three FMR_ELAB-147 warnings on KV indexing remain open.

The run used all eleven SVFs, one thread on CPU 21 and a 25 GiB
address-space cap. It took 6,929 seconds and peaked at 20,957 MB.
The profile accepted 1,762 of 2,056 guidance commands including 130
multiplier commands. Two share and 292 uniquify commands were rejected.
Fourteen negative controls detected corrupted bindings, point reports,
scope changes and other evidence errors.

Use the same uncut diagnostic directory, leaf proofs and mapped
partitions as in the [writeback run](#matrix-writeback-proof-boundary).
The diagnostic supplies the original point inventory for the audit.

```bash
flow=synth/dc_fm_openroad
export NATIVE_OUTER_BASE="$(realpath "$RUN/diag")"
NATIVE_OUTER_PROFILE=arithmetic NATIVE_OUTER_SVF=top \
    bash "$flow/run_native_outer_fm.sh" "$RUN/arithmetic" "$elab" "$partitions" \
    "$RUN/leaves" "$RUN/leaves" mapped0 mapped1 mapped2
python3 -B "$flow/test_native_arithmetic.py" "$RUN/arithmetic" "$RUN/negative" \
    --base "$NATIVE_OUTER_BASE"
```

## Output aliases at SRAM boundaries

VCS X-2025.06-SP1 exposed a second import issue on the first two
LPU memory exports. Reading a clean word at address 0 returned
`ecc_syndrome=Z0Z0` instead of `0000` in each test. Both routed netlists
omitted the drivers of bits 7 and 15. These are the high bits of two
SECDED syndromes. The gate definition connects `syndrome[7]` to the
`single_err_detected` output. OpenDB had retained the data path but lost
this output connection. Both exports are rejected. The other aliases
below are handled preventively.

The [updated import](native_output_alias.json) retains the 5,192
[input adapters](#cluster-import-feedthroughs) and covers all 20 direct
output-to-output assignments across nine definitions in this map.
After hierarchy expansion, the additional 5,143 BUFx2 instances comprise
648 SECDED, 1,296 PCS, 24 DMA, 2,048 MXM, 199 head reduction and 928
division connections. The new import contains **15,333,633 standard
cells and 944 SRAM macros** before placement. The original mapped
artifact is unchanged.

The [independent bit specification](../synth/dc_fm_openroad/native_output_alias.py)
checks slices, concatenations and repeated sign bits. Reversing each
edit must reproduce the original Verilog bytes. In each isolated output
probe OpenDB checked the driver count, source and destination terminals
and physical buffer master. The nine new probes covered 969 buffer
connections. All nine and the four earlier probes passed. Each emitted
20 STA-1212 library warnings. Python rejected 45 additional corruptions
and all 20 original ones. This is a connectivity check of extracted
definitions. Full-cluster placement and routing remain open. The
measurements used node02, CPU 21, one thread and a 1 GiB cap per
OpenROAD process.

```bash
flow=synth/dc_fm_openroad
bash "$flow/run_asap7_7nm_signoff.sh" "$RUN/import" native_cluster_import "$RUN/gates"
python3 -B "$flow/test_native_cluster_import.py" "$RUN/import/native_cluster"
python3 -B "$flow/test_native_output_alias.py" "$RUN/import/native_cluster"
```

## Matrix SRAM partitions

These measurements use the native RTL frozen at `9d0a188` and the
gate hash recorded in the extraction receipt. They predate the parallel
[DOT and DMA changes](DOT_DMA_INTEGRATION.md) at `a62ecac`. For an
exact replay, use the tree at `33886a0` including these physical scripts.

The [measurement file](native_matrix_storage.json) covers all three
distinct storage designs in the mapped matrix engine. The [extractor](../synth/dc_fm_openroad/native_matrix_storage.py)
checks instance paths against the entire 192-definition import. The
matrix has eight 2,048 × 144 instruction banks of four macros each,
15 copies of one 16-macro MEM and one other 16-macro definition for
chip 7 west. These account for the remaining **288 macro instances**
in the 944-macro map after IMEM (512), CFG (80) and KV (64).

**These are isolated routes of three definitions.** Each repeated
definition was placed once. The measurements exclude parent wires,
cross-partition clocks, and the rest of the 15.33 M-cell implementation.
The three earlier storage measurements used the maps identified in their
respective reports. No claim of full-cluster timing follows from adding
these macro counts.

OpenROAD v2.0-17598-ga008522d8 used a 2 ns clock, TT and SS RVT standard
cells and identical TT fakeram tables for both corners. Values are worst
slack in ps using estimated global-route parasitics. Each run finished
with 0/0/0 global routing overflow and zero maximum capacitance violations.

| Partition | TT setup | TT hold | SS setup | SS hold | Slew violations | Wire µm |
|---|---:|---:|---:|---:|---:|---:|
| Instruction bank, raw | +1416.4709 | +59.0933 | +1357.3760 | +17.7163 | 13 | 24281 |
| Instruction bank, buffered | +1416.4709 | +59.0933 | +1357.3760 | +17.7163 | 0 | 25128 |
| MEM, shared definition | −1512.1255 | +2.1851 | −2773.1321 | −36.2732 | 167 | 669104 |
| MEM, chip 7 west | −1512.1255 | +2.1851 | −2773.1321 | −36.2732 | 167 | 669104 |

The first instruction-bank hold repair requested 35 ps extra margin
and reached RSZ-0060 after inserting 101 buffers. At zero extra margin
both runs retained all four SRAM clock sinks and added 39 hold buffers.
The [buffered trial](../synth/dc_fm_openroad/native_kernel_buffers.py)
inserted one driver on each address and control wire feeding the four
macros. The two SDCs differ only in the timestamp. The 13 new buffers
are physical changes to the isolated bank. The assembled map still
contains the original bank. Each of the 12 unconstrained endpoints
was a separate grounded padding input.

The two MEM exports were independently extracted and routed. Both
contain 19,051 standard cells before placement, including 296 identity
buffers. Both have 1,557 clock sinks and 4,278 hold buffers. All 64
unconstrained endpoints per MEM were individually traced to distinct
TIELOs on 16 address-extension pins and 48 data padding pins. All 16
syndrome outputs now have drivers. The checks rejected 24 mutations
on the four routed exports. RSZ-0065 and 20 STA-1212 warnings remain
per run. Both MEMs also emitted RSZ-0062. Their SS reports each have
726 nonpositive setup paths and 97 nonpositive hold paths.

**VCS X-2025.06-SP1** replayed the unmodified global-route exports with
the ASAP7 functional models at default delay, without SDF. Each
instruction bank passed all 2,048 words (294,912 bits). Each MEM passed
all 4,096 rows (524,288 bits) and 144 single-bit error injections. The
[testbench](../synth/dc_fm_openroad/tb_matrix_memory.sv) derives Hamming
positions independently and checks the syndrome including the overall
parity bits that were [undriven in both earlier exports](#output-aliases-at-sram-boundaries).
Each of the four replays detected a deliberately corrupted first write.
The MEM builds each emitted 141 TFIPC warnings. Neither instruction bank
build emitted a VCS compile warning. The runs used one thread on CPU 21
of node02 and a 6 GiB limit per OpenROAD process.

Use the [corrected import](#output-aliases-at-sram-boundaries). Use new
output paths for each run. Omit `OR_NATIVE_KERNEL_BUFFERS` for the raw
instruction bank.

```bash
flow=synth/dc_fm_openroad
export OR_NATIVE_PERIOD_NS=2.00 OR_NATIVE_MEMORY=6g
OR_HOLD_MARGIN_PS=0 OR_NATIVE_KERNEL_BUFFERS=1 \
  bash "$flow/run_asap7_7nm_signoff.sh" "$RUN/bank" native_matrix_mapped \
    "$RUN/gates" "$RUN/import/native_cluster" kernel
OR_HOLD_MARGIN_PS=35 bash "$flow/run_asap7_7nm_signoff.sh" "$RUN/memory" \
  native_matrix_mapped "$RUN/gates" "$RUN/import/native_cluster" lmem lmem7w
for part in kernel lmem lmem7w; do
    base="$RUN/memory"
    if [ "$part" = kernel ]; then base="$RUN/bank"; fi
    d="$base/native_$part"
    bash "$flow/run_matrix_gate.sh" "$d" "$RUN/gl_$part"
    python3 -B "$flow/native_matrix_receipt.py" "$d" "$RUN/gl_$part" "$ASAP7_PDK"
    python3 -B "$flow/test_native_matrix_receipt.py" "$d"
done
```

## LPU operator inventory

The LPU inside each of the eight links uses the same module definition.
In the [first complete point inventory](native_lpu_cut_inventory.json)
Formality X-2025.06 returned **INCONCLUSIVE** for this definition.
Its only black boxes are 32 SRAMs per side. No verify-point selection,
exclusions or SVF were used. The 51,183 original matches have the same
paths on both sides as the uncut inventory. For 80 second-counter bits
in the two MEM slices, FM propagated the reference constant later, moving
DFF/DFF0 to DFF0/DFF0. The audit permits exactly those type changes.

| Group, both MXMs combined where applicable | Passed | Unverified |
|---|---:|---:|
| Original registers | 46,842 | 818 |
| SRAM inputs | 1,696 | 0 |
| Ports | 1,824 | 3 |
| New signed 16 × 16 product cuts, retained bits 31 through 8 | 2 | 6,142 |
| New first-level 27-bit sum cuts | 6,912 | 0 |
| New pe_prod16 cuts | 3,669 | 4,523 |
| Total | 60,945 | 11,486 |

Zero failed or aborted points were reported. The match report also lists
124 unread reference objects. FM-399 flagged 2,495 implementation nets.
The [binding code](../synth/dc_fm_openroad/native_lpu_arithmetic.tcl)
queries operator pins in the module definition and resolves the nets
separately for each MXM instance. Every added cut must itself be verified.
Eight corruptions to disposable copies of the selection, script, bindings,
remaining pairs, unmatched registers, black boxes, cuts and status were
rejected. This run used CPU 21 on node02 with one core, a 14 GiB address
space limit and Low effort. FM reported 10,282 s and a 4,316 MB peak.

The 4,128 unmatched DFF0X points are all on the reference side. They
cover the east ingress at slice 0 and west ingress at slice 7, each
with 16 channels of 128 data bits and one valid bit. In a separate
[RTL harness](../synth/dc_fm_openroad/native_fabric_edges.sv) Yosys
0.53+81 (86282027c) proved all those outputs zero after one transition
from arbitrary state and inputs, using async2sync and two SAT time steps
with the first skipped. Independently forcing east valid or west data
high produced counterexamples. The original run used CPU 21, a
2,200,000 KiB address space limit and 156.75 MB peak. This checks the RTL
boundary invariant only. It leaves the FM comparison counts unchanged.

Use the inputs from the matrix shell section. Both FM jobs below return
nonzero on a timeout. Retain their reports and check the log result before
running the inventory audit. It writes JSON and also returns nonzero if
any matched point remains open.

```bash
flow=$(realpath synth/dc_fm_openroad)
NATIVE_PREPARE_ONLY=1 bash "$flow/run_native_matrix_fm.sh" "$RUN/L" "$elab" "$partitions" lpu mapped0 mapped1 mapped2
bash "$flow/run_native_edges.sh" "$RUN/L" "$RUN/edges"
bash "$flow/run_native_lpu_arithmetic.sh" "$RUN/inventory" "$RUN/L" inventory
bash "$flow/run_native_lpu_arithmetic.sh" "$RUN/cuts" "$RUN/L" cuts
(cd "$RUN/cuts" && python3 -B "$flow/native_lpu_arithmetic.py" --base "$RUN/inventory" > checked.json)
```

### Incremental result

[Continuing the saved FM session](native_lpu_increment.json) with
`verify -incremental` and high verification and datapath effort retained
all earlier passing pairs. Another 1,620 passed, including 138 registers,
1,469 pe_prod16 bits and 13 retained product bits. **62,565 of 72,431
passed, 9,866 unverified, zero failed and zero aborted.** FM X-2025.06
again returned INCONCLUSIVE on timeout after 11,779 s elapsed, using
4,071 MB peak and CPU 21 on node02 under a 14 GiB address space limit.
The remaining obligations are 6,129 signed product bits, 3,054 pe_prod16
bits, 680 registers and three ports. This result supersedes the earlier
count on the same point set.

The checker rereads the parent reports, compares the saved session with
the original checkpoint, rejects any lost passing pair and checks all
cutpoints, exclusions, black boxes and unmatched points. A second
preparation reproduced the checkpoint, pre-match report and Tcl byte for
byte. To resume from the first timeout, retain the original work directory
and use a new destination. The command returns nonzero on an incomplete
proof and records the inventory in `checked.json`.

```bash
bash "$flow/run_native_lpu_increment.sh" "$RUN/increment" "$RUN/cuts" "$RUN/inventory"
```

## Frozen server regression

VCS X-2025.06-SP1 Full64 and UVM 1.2 ran all **48 suites** from
`9d0a1884aeca5e5c37eabda821c6b3fbcbeae5ba` on rgsver (node02).
The [160 case records](../uvm_tb/vcs/snapshot_9d0a188.json) cover 137
passes and 23 expected failures with named diagnostics. They identify
the accepted run directory and SHA-256 of each simulation log.
The [build and retry evidence](native_vcs_rgsver.json) includes the
compile logs' digests, model and external input hashes, and the original
timeout evidence. The 472 tracked design, software and bench files
remained unchanged through `33886a0`. Later changes to the DMA and
dot-product RTL are outside this snapshot.

The initial run completed 46 suites successfully and returned nonzero.
The host timeout expired for seed 9262 at 2,400 s and seed 9203 at
600 s. A separate source copy changed only the two timeout files to
14,400 s. All three turbo_pool64 and four turbo_pool cases passed
there. All 70 and 22 generated hex files respectively matched the
originals by name and SHA-256. Both full-suite replacements are counted
once. The initial run used CPU 20 and the retries CPU 21, each with
one worker, single-threaded libraries, a 10 GiB process limit and no GPU.
The 48 accepted builds reported 28 TFIPC warnings and one PCWM-W
warning (the five-bit beat into the six-bit local row port of
`groq_decode_batch`). The native layer build had neither warning.

* The [native regression](native_layer_measured.json) matched the
  independent integer reference on 124,864 values in each of seeds
  9710, 9711 and 9712. Each 1,856-record trace also matched the
  corresponding legacy, ASAP7 and IHP runs byte for byte. The four
  linked layer suites passed eight positive tests and five named
  negative tests.
* In the separate tail_long bench 8,192 requests retired in 512
  batches with 45,252,608 checks over 11,131,083 cycles. The network
  stories_decode_stream bench accepted and retired 284 requests with
  1,568,816 checks over 20,056,256 cycles. These bench counters do
  not measure throughput of the native VLIW program.

The existing auditor accepts the snapshot as a run index. Run it on
the original log tree, retaining both initial and recovery directories.
Compare the regenerated record with the snapshot byte for byte.

```bash
snapshot=uvm_tb/vcs/snapshot_9d0a188.json
python3 -B uvm_tb/vcs/audit_snapshot.py "$archive" "$snapshot" > "$check/replayed.json"
cmp "$snapshot" "$check/replayed.json"
python3 -B uvm_tb/vcs/native_layer/verify_regression.py "$archive/runs/"{q12_pipeline,linear_vliw,full_layer_vliw,native_layer}
```

## Paired CFG route

The [80-macro CFG result](native_cfg_paired.json) uses the same hierarchical
gate input as the [earlier diagnostic](#hierarchical-parameter-gate-replay).
The SDC command sets at CTS and global routing match the earlier ones,
including the 2 ns clock and 200 ps I/O delays. No new timing exception
was added. OpenROAD v2.0-17598-ga008522d8 estimates parasitics from global
routing. Both corners use the same TT SRAM timing table. Only the RVT
standard-cell libraries change between TT and SS. These results cover
the extracted parameter block. Detailed route, extraction, SDF timing
and full-cluster timing remain open.

| Corner | Setup WNS (ps) | Hold WNS (ps) | Nonpositive max / min paths |
|---|---:|---:|---:|
| TT | +680.6674 | +97.0486 | 0 / 0 |
| SS | +100.9026 | +186.6749 | 0 / 0 |

Each stripe now has its two pages adjacent by lane. The four rows hold
two stripes apiece, one on each outer edge with four central LUT replicas.
A separate readback of the routed ODB passed placement checks and verified
80 macro locations and the pin regions of 1,024 line outputs, 512 LUT
outputs and the clock. The die measures 567.0 × 752.76 µm. Global routing
reported 754,146 µm of wire and zero horizontal, vertical and total
overflow. The max slew and capacitance reports contained zero violations.
The 560 unconstrained endpoints were exclusively macro padding inputs,
each driven by a separate low tie.

The first compact layout still had 171 nonpositive SS setup paths and
seven slew violations after timing repair. Pairing the pages and locating
the outputs by stripe reduced these counts to zero in the new flow.
The resizer keeps existing buffers during setup repair, limits signal
wire lengths to 100 µm, and uses a 125 ps hold margin. The route log
contains 20 STA-1212 library warnings and one RSZ-0065 short-wire warning.
Two preparations produced byte-identical routed Verilog and equal reported
slacks. VCS X-2025.06-SP1 with default delays passed 3,072 line,
16,400 LUT and 17,480 DMA checks. The build had three TFIPC warnings.
The IMEM in this bench is a companion model. The routed component is CFG.

Runs used CPU 20 on node02, one thread, and container memory caps of
10 GiB for CTS and 14 GiB for routing. Independent placement readback
hit a 4 GiB limit and succeeded in a 10 GiB container. To replay, use
the frozen design inputs from `33886a0` with the updated scripts in
`synth/dc_fm_openroad` and the corresponding complete mapped cluster.
Choose fresh output paths, with `mapped` pointing to the directory
containing `map.sha256`.

```bash
flow=synth/dc_fm_openroad
OR_CFG_PAIRED=1 OR_NATIVE_MEMORY=10g OR_NATIVE_PERIOD_NS=2.00 \
  bash "$flow/run_asap7_7nm_signoff.sh" "$RUN/cts" native_storage_mapped "$mapped" params
OR_CFG_PAIRED=1 bash "$flow/native_route_checkpoint.sh" "$RUN/cts/native_params" "$RUN/paired"
bash uvm_tb/vcs/native_sram/run_gate.sh params "$RUN/paired" "$RUN/paired_gate"
```

## Hierarchical logic equivalence

Formality X-2025.06 returned **Verification SUCCEEDED** for the
[uncut LPU](native_lpu_guided.json). All 51,183 matched compare points
passed, including 47,580 DFF pairs, 80 constant register pairs, 1,696
SRAM input pins and 1,827 ports. There were zero failed, aborted,
unverified or unmatched comparison points. There was no point selection,
exclusion or arithmetic cut. This supersedes the earlier LPU experiments
that added 21,248 cuts. Those counts have a different denominator.

[The assembly check](../synth/dc_fm_openroad/native_hierarchy_proof.py)
rebuilds the full implementation digest and the actual gate input at
each of the three parent boundaries. It checks each leaf implementation
against its DC export and the corresponding FM input manifest.
The [ten results](native_hierarchical_lec.json) compose on one repaired
148,965,454-byte netlist with 43 partition roots and 1,634 definitions.
The parent and child counts overlap at the interfaces.

| Checked boundary | Formality result | Instances represented |
|---|---:|---:|
| [Outer logic and its arithmetic cut sources](#arithmetic-cutpoint-proof) | 93,933 passed | 1 |
| [Matrix shell with repaired interconnect](#matrix-shell-equivalence) | 46,333 passed | 1 |
| LPU link with the complete core | 51,183 passed | 8 |
| [Seven distinct leaves](#register-file-and-arithmetic-leaf-proofs) | 22,428 passed | 112 |

The coverage check recomputes the instance multiplicities of every DC
block. It accounts for 656 SRAMs in the outer logic, 32 directly in the
matrix shell and 32 in each of the eight LPUs, for 944 total. This is
hierarchical equivalence under the reported Synopsys Auto Setup assumptions
and common SRAM black-box interfaces. The SRAM implementations, predictive
ASAP7 gate map, timing and later changes to DMA RTL are outside this
comparison. The flat FM attempts exceeded memory. The outer comparison
still has the three documented KV indexing warnings.

### Recreating the LPU guidance

The original DC session ran out of memory after writing twenty child DDCs.
FM-339 rejected the unfinished SVF. Replaying those same twenty designs
from the same elaborated DDC and closing the SVF before mapping Dragonfly
produced a readable 109,568-byte guide. All twenty re-exported Verilog
files matched the original exports byte for byte after removing the date
comment. DC X-2025.06-SP4 used one core on node02, CPU 21, with an 18 GiB
address space limit. Mapping took 4,890 s with a 9,013 MB peak. The export
took 220 s with an 817 MB peak. The logs list six TIM-134 warnings and
178 Verilog writer warnings.

FM accepted 6,940 of 7,511 guidance commands, including all 130 multipliers
and 4,128 constant registers. The rejected commands comprise 565 uniquify
and six transformation tree operations. FM-622 reported missing guide file
information for 15 files. FM-399 listed 2,495 undriven implementation nets
and the match report listed 124 unread reference objects. FM used CPU 21,
a 14 GiB address space limit and 6,069 MB peak over 5,452 s.
The original result reader expected exactly 4,128 unmatched reference
registers and failed after FM exited successfully. The new guided reader
requires **zero** unmatched points and accounts for both sides of every
passing pair. Ten altered report copies were rejected. The original
unguided check is preserved for historical comparisons.

Use the frozen RTL at `33886a0` and these updated flow scripts. The
prefix directory can serve as the prior checkpoint for the existing
partition launcher. With an already prepared LPU workspace, run the
guided comparison directly. A preparation-only replay reproduced the
Tcl and all proof input digests.

```bash
flow=synth/dc_fm_openroad
bash "$flow/run_native_lpu_prefix.sh" "$RUN/prefix" "$elab"
NATIVE_PREPARE_ONLY=1 bash "$flow/run_native_matrix_fm.sh" "$RUN/L" "$elab" "$partitions" lpu mapped0 mapped1 mapped2
bash "$flow/run_native_lpu_guided.sh" "$RUN/guided" "$RUN/L" "$RUN/prefix"
```

For the archived run, supply the assembly manifest, partition root,
the three FM directories and the two leaf proof roots in that order.
The last three arguments are the names of the corresponding DC stages.
The checker binds the published report hashes to these specific logs.
A new run will have different timestamps and needs its own receipts.

```bash
python3 -B "$flow/native_hierarchy_proof.py" "$assembly" "$partitions" "$outer" "$matrix" "$guided" "$leaves" "$sxm" mapped0 mapped1 mapped2
```

## Physical instruction slot

The [repeated 32,768 × 144 slot](native_imem_slot.json) was extracted
from the original full-depth IMEM mapping. The [adapter](../synth/dc_fm_openroad/native_imem_slot.py)
first checks the complete source hash and all eight instances. It walks
the read logic back from the 144 outputs. The only signals shared between
groups are four page select registers and their complements. Twelve
groups of up to thirteen bits receive these signals through 96 buffers
driving 4,320 input connections. Removing those buffers and reversing
the wiring must reproduce the source logic exactly.

The four registers and their inverters sit in the central channel. The
64 macros form four groups of 16 pages. The page registers use a separate
three-buffer branch of the same clock. The route checker traces all 68
clock inputs through non-inverting buffers to the primary clock. It also
checks that all 192 unconstrained endpoints are the expected padding
pins with individual low ties. Mutations of a clock source, a register
clock connection, a RAM cell type and a tie driver were rejected.

| Slot after global routing at 2 ns | TT setup | TT hold | SS setup | SS hold |
|---|---:|---:|---:|---:|
| Slack (ps) | +573.1669 | +132.4602 | +199.4973 | +201.1483 |
| Nonpositive paths | 0 | 0 | 0 | 0 |

OpenROAD v2.0-17598-ga008522d8 reported 460,799 µm of wire in an
891.0 × 389.88 µm slot with zero overflow, slew or capacitance violations.
It emitted two RSZ-0065 and 20 STA-1212 warnings. Both standard-cell
corners use the same predictive TT SRAM timing data. The numbers use
estimated global-route parasitics on one slot. They exclude the ICU and
wires between slots.

VCS X-2025.06-SP1 with default delays exercised eight instances of the
routed slot with the original mapped IMEM parent and ICU. It checked
32,768 rows, 262,144 slot payloads, 15 delay instructions and 128 stalls.
Flipping a write failed at row 0, slot 0. The compile reported three
TFIPC warnings. Two runs produced byte-identical mapped, routed and
composed Verilog. This checks the new composition without SDF. The old
[monolithic route](#imem-gate-replay) still has its separate default-delay
failure. Both runs used CPU 21 on node02, one thread, with a 10 GiB
OpenROAD memory cap.

```bash
# imem_dir contains the archived groq_native_imem_mapped.v from the full cluster.
bash synth/dc_fm_openroad/run_native_imem_slot.sh "$imem_dir" "$RUN/slot"
```

## Routed IMEM with ICU

The [eight-slot parent](native_imem_parent.json) includes the ICU, the
original slot muxes, eight full-depth banks and all parent clock branches.
Each instance uses the [same 64-macro slot](#physical-instruction-slot),
giving 512 SRAMs after expansion. This is the outer instruction store of
`groq_native_cluster`. The separate 32 matrix IMEM macros and the
rest of the cluster are outside this physical boundary.

OpenROAD exported LEF and two Liberty views **in the same process as
global routing**, with estimated wire RC still active. Reloading a saved
ODB and reading guides had changed TT setup slack from +573.1669 to
+910.824 ps. We discarded that export. Two fresh runs had byte-identical
slot gates, LEF and Liberty, with the original four slacks intact. The
checker verifies 161 synchronous inputs, 144 read outputs and one clock
per slot, including setup, hold and clock-to-output arcs. Twelve damaged
library views and four parent wiring mutations were rejected on node02.

Dense legalization hit container limits at 10 and 17 GiB. The sparse
flow works on free intervals in 6,560 rows of 34,800 sites. After
each legalization it checks the OpenDB readback for grid alignment,
orientation, bounds and overlap. The two experiments had identical
input Verilog, slot views, first legalized coordinates and SDC except
for its timestamp. The second run re-estimated placement RC before
clock repair and ran an extra design repair after the first legalization.
It added 12,707 buffers on 6,777 nets and resized 12,695 cells.
After re-legalization and CTS the parent had 36,353 standard cells.
The clock check traced eight macro pins and 952 register clocks to
the root through non-inverting buffers.

| 2 ns parent run | TT setup / hold, ps | SS setup / hold, ps | Slew / cap violations | GRT overflow |
|---|---:|---:|---:|---:|
| First legalization and CTS | −5,889.5308 / −2,508.1240 | −6,980.2109 / −3,331.4983 | 5,405 / 15 | 0 / 0 / 0 |
| Additional repair and CTS | −4,978.9766 / −2,643.6650 | −6,172.3926 / −3,430.4436 | 2,721 / 0 | 0 / 0 / 0 |

**Timing remains open.** Setup improved and hold deteriorated on both
corners. The worst paths still run from slot 1 to `fault_o` and from
`enable_i` to ICU register `_12946_`. The [flat IMEM](#compact-imem-global-route)
has better timing than either parent run. OpenROAD v2.0-17598-ga008522d8
reported no unconstrained parent endpoints. Both corners use the same
predictive TT SRAM tables. These are hierarchical global-route estimates
with abstract block boundaries, before detailed routing or SDF. There is
no full-cluster timing claim.

VCS X-2025.06-SP1 used the original 10 ns testbench clock and default
cell delays without SDF. The first routed composition failed the
`NOP_DELAY` check at row 2,047. The second routed composition passed all
32,768 rows, 262,144 slot reads, 15 delay instructions and 128 stalls.
Flipping a write failed at row 0, slot 0. Both builds had 11 TFIPC
warnings. This functional replay uses the routed parent and child gates
together. The separate 374,592-value numerical test runs on RTL.

Run on one CPU with a fresh output path. The measured node02 run used
CPU 21 and at most 14 GiB per container. The flow stops on lost timing
arcs, stale inputs, placement errors, overflow or replay errors. It
records negative slacks and electrical violations in `parent/route/parent.json`.

```bash
bash synth/dc_fm_openroad/run_native_imem_parent.sh "$imem_dir" "$RUN/imem_parent"
```

## Native replay after the DMA change

[Measured results at 579bc1b](native_dma_replay.json) cover the current
banked RTL after the parallel DOT and DMA changes. The [48-suite
regression](#frozen-server-regression) stays pinned to `9d0a188`. Of the
three changed RTL files, only `groq_pcie_c2c_dma.sv` occurs in the
[native design file list](../uvm_tb/vcs/native_layer/dut.f).

On rgsver (node02), VCS X-2025.06-SP1 with UVM 1.2 and the ASAP7
functional model ran all five `native_layer` tests. Seeds 9710–9712
matched **374,592 of 374,592** fixed-point values. Each 1,856-record
trace was byte-identical to the earlier banked run and the corresponding
frozen regression trace. The [numeric receipt](native_layer_measured.json)
was also byte-identical. Seeds 9713 and 9714 rejected cold append and
missing EXP respectively. Five compiler tests passed. Native Verilator
5.037 `-Wall` and Yosys 0.53+81 slang checks were clean.

The [DC inventory](native_dc_reassembled.json) contains one
`groq_pcie_c2c_dma_128_144_4_s00000002_s0000000a` instance.
Formality X-2025.06 compared the old and new RTL directly with that
10-bit address width. All 847 compare points passed, comprising 485 ports
and 362 DFFs. There were no unmatched or failing points. Formality
listed 236 unread DFFs separately. In a disposable copy, inverting
`parity_bad` in the assignment to `payload_parity_err_o` produced
20 failing points including that output. The existing 3-bit and 16-bit
checks also passed with 833 and 859 points respectively.

This comparison covers the changed DMA at its native parameters. The
[DC netlist and ten proof boundaries](#hierarchical-logic-equivalence)
retain their archived inputs. We ran one worker on CPU 21 with per-process
virtual-memory limits of 10 GiB for VCS and 8 GiB for Formality.
Use the [native SRAM regression commands](NATIVE_Q12.md) and run the
DMA comparison in a fresh directory.

```bash
OR_CPUS=21 bash synth/dc_fm_openroad/run_dma_grant_fm.sh "$RUN/native_dma_10" 10
```

## Lockstep fetch equivalence

[The new IMEM](../rtl/groq_native_imem.sv) at `10fdb49` replaces the
independent outer PCs with a lockstep pipeline. DC X-2025.06-SP4 kept
all 512 SRAMs. Formality X-2025.06 used the new SVF and matched 29,580
points with zero unmatched. The total comprises 27,136 macro input pins,
1,195 output port bits and 1,249 registers. SRAM outputs are unconstrained
on both sides of the same black box. The functional model is tested
separately in [VCS](native_prefetch_layer.json).

The [incremental assembly](native_prefetch_lec.json) removes the previous
IMEM, 32K slot bank and its general ICU. It checks the old 1,152-bit
slot order, the new bus width, the eight bank instances and the 512
macro references. It preserves 147,481,254 bytes across 40 partitions,
including the LPUs' own ICUs, and expands to 944 SRAMs in 1,607 module
definitions. The earlier [DMA proof](native_dma_replay.json) covers
the unchanged DMA gate partition. Only the new IMEM has a fresh RTL
versus gate proof here. The assembly check verifies the identities and
interfaces of reused blocks.

Reproduce with one worker on an assigned CPU. Use fresh directories and
the archived checked assembly and its RTL snapshot.

```bash
f=synth/dc_fm_openroad
bash "$f/run_native_banked_lec.sh" "$run/imem" groq_native_imem
mkdir "$run/assembly"
checker=$(realpath "$f/native_prefetch_link.py")
(cd "$run/assembly" && python3 -B "$checker" "$checked30" "$rtl_snapshot" "$run/imem" > joined.json)
```

The structural DC run uses class.db and 100 ns. It carries warnings for
parameter syntax, sign conversion, high fanout, port aliases, identifier
rules and Verilog output. This run gives no predictive 7 nm frequency.

## Updated ASAP7 hierarchy

The [new mapped hierarchy](native_prefetch_asap7.json) retains all
944 memory instances and all 192 module definitions. The outer
fetch unit has 1,217 registers outside the slot macros. It now accounts
for 33,765 cells with its eight expanded banks. Its predecessor used
35,956 cells. All eight internal LPUs still instantiate the general
ICU even though the shared definition bears the old outer instance name.

The checked 18-group map is the starting point. Only the parent fetch
logic and its bank distribution change. The DMA uses the previously
verified native address width. The script checks every RTL input hash,
the old slot, 13 named parent ports, transitive instance counts and
the previously measured 15,333,633 cells before reporting the new count.
The linear32 subtree contributes 11,108,840 cells. The top contributes
647,528 cells outside its children. ABC reports multi-output library
cells and a combinational network during mapping.

```bash
flow=synth/dc_fm_openroad
bash "$flow/map_native_prefetch.sh" "$run/mapped"
mkdir "$run/cluster"
python3 -B "$flow/native_prefetch_asap7.py" "$original_groups" "$adapted_import" \
    "$original_imem" "$run/mapped" "$run/cluster" > "$run/cluster/inventory.json"
```

These are pre-placement totals. The cluster needs connected, timed
child views and a routed parent for full-chip timing. The memory
experiments below the top have independent netlist hashes.

## KV control specialization

In the [native cache](../rtl/groq_native_kv.sv), repair, MBIST, host
access and byte masking are fixed at the caller. Flattening down to the
eight SECDED boundaries before synthesis lets Yosys propagate these
constants. This optimization is specific to the cache. General LPU
memory still exposes these controls.

The [standalone gates](native_kv_specialized.json) contain 7,236 standard
cells including seven flops and retain 64 SRAMs. The corresponding
subtree in the checked hierarchical map contains 59,811 standard cells.
The two numbers describe different inputs to placement. Do not subtract
the difference from the assembled cluster total. VCS X-2025.06-SP1 with
the public cell and SRAM models checked all 512 addresses in three passes.
A flipped write triggered a mismatch on the first read. The test covers
786,432 payload bits without SDF. The physical trial uses the gates
directly from ABC. A separate XOR expansion experiment changed the
eight tree sizes and is excluded from this result.

```bash
bash synth/dc_fm_openroad/run_native_kv_specialize.sh "$run/kv_map"
```

## Balanced LPU memory

The [16-macro LPU MEM run](native_lmem_tree.json) uses a 243 × 389.88 µm
floorplan, two rows of eight memories and a clock pin at mid-height.
The mapped SECDED module grew from 603 to 804 XOR/XNOR cells. Its
longest parity tree fell from 38 to 9 gates. All 80 cone endpoints have
the same input multiplicities and inversion parity. A second generation
matched the input to OpenROAD byte for byte.

| 2 ns, global route RC | Setup WNS (ps) | Hold WNS (ps) | Nonpositive setup / hold paths |
|---|---:|---:|---:|
| TT | +67.1491 | +66.9819 | 0 / 0 |
| SS | −591.2284 | +66.8313 | 233 / 0 |

Both standard-cell corners use the same predictive SRAM timing table.
Global-route overflow was 0/0/0. Seven slew violations and zero
capacitance violations remain. The largest slew miss is 2.22 ps.
All 64 raw timing coverage warnings were traced to distinct low ties
on 16 unused address bits and 48 padded write bits. No exceptions
were added. SS setup is limited by bank selection through error
correction to the output. This measurement covers one extracted
`groq_native_lmem` configuration, excluding the separate `lmem7w` view.

VCS checked all 4,096 words (524,288 payload bits) and 144 single-bit
injections with the routed gates and caught a flipped write at row 0.
The gate compilation logged 102 TFIPC warnings. This replay has no SDF.
The run used a single OpenROAD thread. Its affinity moved from CPU 21
to 32–35 and then 44 as other server jobs started. Timing data uses
estimated wire parasitics. Rerun with the original extracted map.

```bash
OR_THREADS=1 bash synth/dc_fm_openroad/run_native_memory_grt.sh lmem \
    "$matrix/native_lmem/groq_native_lmem_mapped.v" "$run/lmem" tree
```

The compact floorplan and clock repair are opt-in. Existing flow entry
points keep their previous settings.

### Native memory select paths

Two separate OpenROAD runs used a 2 ns clock and estimated global-route
parasitics. Both used the same TT SRAM timing table at both standard-cell
corners. The [route and replay records](native_memory_select.json) include
the hashes of the experimental Tcl, mapped inputs, routed gates and logs.
The shared launcher now selects the corresponding settings by profile.

| Partition | SRAMs | Corner | Setup WNS (ps) | Nonpositive setup endpoints | Hold WNS (ps) |
|---|---:|---|---:|---:|---:|
| Specialized KV | 64 | TT | −310.23 | 329 | +57.63 |
| Specialized KV | 64 | SS | −1,035.68 | 513 | +51.48 |
| LPU MEM with local bank selects | 16 | TT | +272.67 | 0 | +45.86 |
| LPU MEM with local bank selects | 16 | SS | −294.23 | 258 | +41.82 |

Both runs reported zero overflow, nonpositive hold endpoints, max slew
violations and max capacitance violations. All uncovered SRAM pins had
individual low drivers. KV used 256 address pads and 192 write-data pads.
LPU MEM used 16 and 48. No timing exceptions were added.

The KV map fixes native-only controls before optimizing the memory array.
The worst SS path runs from the bank select register to fault_o. The LPU
MEM run starts from the balanced parity trees and duplicates 52 register
and 52 inverter drivers. The largest select fanout fell from 289 to 9.
The script collapses the copied names and checks the original pins and
each clone including clock and reset. The worst remaining SS path runs
from the SRAM wrapper through the read mux and ECC to stream_out_data[97].
This experiment covers the 16-macro LPU MEM partition only.

Default-delay VCS functional replay passed 512 KV rows in three passes
(786,432 payload bits), 4,096 LPU MEM words (524,288 payload bits) and
144 SECDED injections. Each flipped write failed at address zero as
expected. The builds reported 3 and 89 TFIPC warnings, respectively.
These replays have no SDF. Integration into the full physical hierarchy
and full-chip timing remain open.

```bash
flow=synth/dc_fm_openroad
OR_CPUS=38-43 OR_THREADS=6 OR_NATIVE_MEMORY=8g bash "$flow/run_native_memory_grt.sh" kv \
    "$kv_map/kv.v" "$run/kv" specialized
OR_CPUS=45-48 OR_THREADS=4 OR_NATIVE_MEMORY=7g bash "$flow/run_native_memory_grt.sh" lmem \
    "$matrix/native_lmem/groq_native_lmem_mapped.v" "$run/lmem_local" replicas
```

Choose available CPU sets on the target host. The two recorded runs used
rgsver (node02).

### Pipelined IMEM after global routing

The [routed parent](native_prefetch_route.json) connects 1,217 registers
and eight instances of the same 64-SRAM slot layout. Its 2 ns clock is
unchanged. The standalone slot meets both predictive corners. The parent
fails both. Its nine uncovered endpoints are constant at both mapping
and routing, including the high opcode bit of each issued slot. The
checker rejects a missing driver, a shared tie or an extra endpoint.

| Corner | Setup WNS (ps) | Hold WNS (ps) | Nonpositive setup | Nonpositive hold |
|---|---:|---:|---:|---:|
| TT | −4,462.28 | −1,696.86 | 2,575 | 1,891 |
| SS | −6,341.09 | −2,238.37 | 2,599 | 2,037 |

The worst SS setup path ends at slot 6 address bit 8. The worst hold
path starts at enable_i. There are 2,660 max slew violations and no max
capacitance violations. Global routing had zero overflow. This run used
estimated wire parasitics, a common TT SRAM table and no SDF.

Default-delay VCS fails on issue row 2,047 with an unknown valid mask and
fault bit. A shorter replay checked each of the eight raw responses for
rows 2,047 and 2,048 at stable samples. All sixteen matched. The raw bus
went through X during the intervening edge. Removing the programmed delay
on row 2,047 did not prevent the failure. This localizes the symptom to
the page transition. The trace alone cannot establish a silicon cause.

On the same composed netlist, +delay_mode_unit passed all 32,768 rows,
262,144 slot reads, 15 delays and 128 stalls. It detected a flipped
write at row zero. That diagnostic does not clear the default failure.
The earlier passing default-delay replay used the original ICU parent.

```bash
flow=synth/dc_fm_openroad
OR_IMEM_PREFETCH=1 OR_CLOSED_SLOT="$closed_slot" OR_NATIVE_MEMORY=12g \
    bash "$flow/run_native_imem_parent.sh" "$imem_input" "$run/parent"
# After the expected failure, reuse the composed gates for the short trace.
bash "$flow/trace_native_imem.sh" "$run/parent/parent/route" "$run/trace"
```

The first run returns nonzero on a gate failure. Run the trace separately.
Set OR_IMEM_DELAY=unit only in a separate diagnostic directory. The
default remains the original cell-model simulation.

### Bounded DC relink

The [DC records](native_prefetch_tiers.json) cover the complete structural
class.db assembly with the pipelined IMEM. A single link exhausted the
16 GiB virtual limit after DC reported 14,148,296 KB allocated. The retry
used three sequential one-core sessions with a 14 GiB limit on rgsver.
The partitioner checks each retained gate export against its source hash.
It preserves all 1,607 definitions and copies complete port declarations,
including DC bus aliases, into the parent views.

| Linked design | Child interface | Direct SRAMs in this tier | Session memory (MB) |
|---|---|---:|---:|
| groq_native_lpu_link | None below the LPU except SRAM | 32 | 2,031 |
| groq_linear32_P_PROGRAM1 | 8 LPU links | 32 | 497 |
| groq_native_cluster | 1 linear32 | 656 | 4,001 |

Each link completed and check_design returned 1. The SRAM total is
656 + 32 + 8 × 32 = 944. Each tier still emits DC diagnostics. The records
include warning counts, unloaded nets, constant outputs and unconnected
ports. Shared cell definitions may appear in more than one tier.

This checks the structural links of the preserved DC implementations and
newly synthesized IMEM. The new [IMEM equivalence proof](native_prefetch_lec.json)
covers 29,580 points. Replacing the IMEM changes the outer boundary of
the older full hierarchy proof. The [subsequent Formality run](#registered-fetch-cluster-equivalence)
checks the new outer logic. A separate older LPU experiment (lpu27) also
reached its 36-hour limit with 50,363 passing, 820 unverified and zero
failing or aborted points. That diagnostic used a different proof setup
from the archived [guided LPU proof](native_lpu_guided.json).

```bash
OR_CPUS=37 bash synth/dc_fm_openroad/run_native_prefetch_link.sh \
    "$checked30" "$rtl_snapshot" "$run/imem" "$run/tiers"
```

### Memory hold repair

[Measured routes and gate tests](native_memory_repair.json) on rgsver
used the same 2 ns constraint throughout. The table gives picoseconds
after global routing with estimated parasitics. The SRAM uses a common
TT table. TT and SS refer to the predictive standard-cell libraries.

| Trial | TT setup | TT hold | SS setup | SS hold | Nonpositive SS setup / hold |
|---|---:|---:|---:|---:|---:|
| KV with local selects | +14.52 | +26.21 | −676.72 | −8.56 | 513 / 3 |
| KV after hold repair and reroute | +17.10 | +58.27 | −676.54 | +45.73 | 513 / 0 |
| LPU MEM with local wrapper controls | +327.34 | +42.42 | −216.22 | +31.92 | 160 / 0 |

All three runs have zero routing overflow and zero max slew and max
capacitance violations. TT has zero nonpositive setup and hold endpoints.
All 448 KV and 64 LPU MEM uncovered endpoints were checked individually
against low ties.

KV replication adds 500 register copies and reduces peak bank select
fanout from 1,152 to 9. Three SS hold violations remained on writes to
the same macro, from data_i bits 98, 97 and 88. The second pass reads
the first global database, repairs hold with 105 ps margin, checks legal
placement and runs global routing again. The critical SS path still ends
at fault_o. The initial replay guard rejected the reroute because two
same-name checkpoint hashes had replaced final output hashes in the
report. The parser now retains both digests. The guard passed after
regenerating the report for the byte-identical routed database and gates.

LPU MEM uses the same bank-select copies as the [previous trial](#native-memory-select-paths).
It adds 37 register copies per SRAM wrapper definition for read clamping
and spare control, reducing the maximum fanout on those controls from 82
to 5. The checker verifies 218 redirected pins per definition. The critical
path now starts at a replicated bank-select register. This experiment
does not change architectural latency or the compiler schedule.

Default VCS replay with no SDF checked all 786,432 KV bits on both routes.
LPU MEM checked 524,288 payload bits and 144 SECDED injections. All three
flipped-write negatives failed at row zero. The builds emitted TFIPC
warnings. These physical variants remain separate from the assembled
cluster map. Neither partition meets the SS setup target.

```bash
flow=synth/dc_fm_openroad
OR_CPUS=38-43 OR_THREADS=6 OR_NATIVE_MEMORY=9g bash "$flow/run_native_memory_grt.sh" kv \
    "$kv_map/kv.v" "$run/kv_local" replicas
OR_CPUS=38-41 bash "$flow/run_native_kv_eco.sh" "$run/kv_local/native_kv" "$run/kv_hold"
OR_CPUS=38-41 OR_THREADS=4 OR_NATIVE_MEMORY=7g bash "$flow/run_native_memory_grt.sh" lmem \
    "$matrix/native_lmem/groq_native_lmem_mapped.v" "$run/lmem_wrapper" wrapper
```

## Pipelined KV reads and score lookahead

The optional two-cycle KV path registers the injected 72-bit codewords before
SECDED decoding. The compiler emits one MEM read before each attention
head. It then issues the next read in the same row as the current score.
The final score has no next read. The cluster checks the delayed layer,
row, head and index before consuming data. A deliberate change from head
zero to one, retaining the same physical GQA bank, raised a device fault
at PC 490.

Use the compiler, RTL and tests from **one profile**. The two schedules
use the same 144-bit slot encoding but their binaries are incompatible.
The preparation script checks seven source hashes both before and after
applying the change. This isolates the experiment from the previously
verified cluster netlist. The default build still has single-cycle KV.

| Native VCS/UVM run | Exact fixed-point values | Busy cycles before | Busy cycles with lookahead |
| --- | ---: | ---: | ---: |
| 9710 | 124,864 | 83,750 | 84,390 |
| 9711, split 15 + 1 | 124,864 | 145,536 | 146,176 |
| 9712 | 124,864 | 83,750 | 84,390 |

Each complete run made 5,440 KV reads and 320 writes. The three 1,856-record
traces matched the single-cycle traces byte for byte. One fill per head
cost 640 extra cycles per run. The full program grew from 18,977 to 19,617
rows. This comparison uses independent fixed-point PyTorch results for
Stories260K. It does not measure floating-point inference error.

[Measured receipts](native_kv_pipe.json) include the two earlier negative
tests, gate replay, and the new standalone KV equivalence check. DC mapped
the design to class.db with 64 memory black boxes. Formality passed 9,138
points with zero unmatched. This covers the KV partition. The new cluster
control and the SRAM interiors are outside that proof. The separate ASAP7
map passed a 786,432-bit VCS replay before placement. Neither test
establishes routed timing.

From a committed checkout, select a fresh run directory with the existing
project environment and the official predictive memory model.

```bash
flow=synth/dc_fm_openroad
bash "$flow/kv_pipe/prepare.sh" "$run/src"
cd "$run/src"
python3 -B uvm_tb/vcs/native_layer/test_program.py
python3 -B -u uvm_tb/vcs/run.py --out "$run/replay" --jobs 1 \
    --asap7-sram "$ASAP7_PDK/verilog/fakeram7_2048x39.v" native_layer
python3 -B uvm_tb/vcs/native_layer/receipt.py "$run/replay/native_layer"
python3 -B "$flow/kv_pipe/check_head.py" "$run/replay/native_layer" "$run/negative"
bash "$flow/run_native_kv_specialize.sh" "$run/kv"
bash "$flow/run_native_banked_lec.sh" "$run/lec" groq_native_kv
```

### KV clock coverage and route

For the two-cycle profile, the first global route left the input of
`clkbuf_leaf_6_clk` floating. STA reported four unclocked data registers
and 452 unconstrained endpoints. The flow rejected that result. The ECO
connected the input to the branch of a nearby clock leaf, replaced its
buffer, legalized and rerouted. A second checker independently follows
non-inverting buffers from 584 registers and 64 SRAMs to the primary
clock. It rejects the broken netlist. The 448 remaining unconstrained
pins are tied to distinct TIELO cells, covering 256 unused address bits
and 192 unused data bits.

[Measured global route](native_kv_pipe_route.json) at 2.00 ns, in ps

| Standard cells | Setup | Hold | Nonpositive setup paths | Slew / cap violations |
| --- | ---: | ---: | ---: | ---: |
| TT | +408.7252 | +46.7448 | 0 | 0 / 0 |
| SS | −148.7457 | +30.7654 | 128 | 0 / 0 |

Both corners use the same predictive TT SRAM table. Routing overflow
was 0/0/0. Default-delay VCS passed 786,432 bits and caught a flipped
write. All 102 TFIPC warnings were on clock load cells. These results
use estimated global-route parasitics and functional simulation without
SDF. The SS setup target remains open.

Run in the prepared KV profile after specialization. The wrapper retains
the initial route and writes the clock ECO under `repaired/native_kv`
when the four unclocked pins occur.

```bash
OR_CPUS=38-39 OR_THREADS=2 OR_NATIVE_MEMORY=8g \
    bash "$flow/run_native_memory_grt.sh" kv "$run/kv/kv.v" "$run/kv_route" pipe
```

## Memory abstracts at 2.25 ns

[Second operating point and hashes](native_memory_views.json). The
2.00 ns target is unchanged. We rerouted each frozen placement at
2.25 ns with the same 200 ps input and output delays and reset held
inactive. The exported gate netlists match the corresponding 2.00 ns
VCS checks byte for byte. Values below are global-route estimates in ps.

| Partition | 2 ns SS setup | 2.25 ns TT setup | TT hold | 2.25 ns SS setup | SS hold |
| --- | ---: | ---: | ---: | ---: | ---: |
| LPU MEM, 16 SRAMs | −216.2244 | +577.3383 | +42.4195 | +33.7757 | +31.9207 |
| Two-cycle KV, 64 SRAMs | −148.7457 | +658.7252 | +46.7448 | +101.2543 | +30.7654 |

At 2.25 ns both independent partitions have zero nonpositive paths,
max slew or capacitance violations and zero global routing overflow.
Both use the same predictive TT memory timing table for TT and SS
standard cells. The LPU result covers the regular MEM partition only.
The two-cycle KV requires the matching compiler and RTL profile.

The checker compared LEF signal names and directions with each Liberty
model and compared timing arcs by type, source, destination and
multiplicity. It checked 746 LPU MEM and 1,039 KV signal pins. A fresh
OpenROAD process loaded both LEFs and all four Liberty files with no
warnings or errors. The abstracts have no power distribution network.
Cluster integration, inter-block timing, detail routing and extracted
signoff remain open.

```bash
flow=synth/dc_fm_openroad
OR_CPUS=38-39 bash "$flow/run_native_memory_view.sh" \
    "$run/lmem_wrapper/native_lmem" "$run/lmem_2250"
OR_CPUS=38-39 bash "$flow/run_native_memory_view.sh" \
    "$run/kv_route/repaired/native_kv" "$run/kv_2250"
```

### IMEM register clock branch

[Post-CTS branch reroute and VCS results](native_imem_branch.json).
We changed the input of `clkbuf_0_clk_regs` from `clk_regs` to
`net25239`, an earlier non-inverting branch of the same clock.
The parent and the composed gate netlists each differ from the
[failing run](#pipelined-imem-after-global-routing) at this single pin.
OpenROAD reused all 32,541 placed parent cells and eight slot layouts.
The clock checker still reaches the root from all 1,217 registers and
eight slots. Overflow was 0/0/0.

VCS X-2025.06-SP1 now passed all 32,768 rows, 262,144 slot payloads,
15 delays and 128 stalls with default delays and the original models.
A flipped write failed at row zero, slot zero. There were 43 TFIPC
warnings. This is a functional result without SDF. The sensitivity to
clock branching warrants timing simulation once the design meets STA.

| Parent at 2 ns, ps | TT setup | TT hold | SS setup | SS hold | Slew / cap |
| --- | ---: | ---: | ---: | ---: | ---: |
| Previous | −4462.2754 | −1696.8569 | −6341.0913 | −2238.3650 | 2660 / 0 |
| New branch | −4522.2432 | −1772.0908 | −6163.4409 | −2157.6260 | 2661 / 0 |

SS improved while TT regressed. The critical SS setup path still goes
from a register through the address logic to slot six. Both corners
fail. The functional fix alone does not establish useful skew or physical
closure. Use the original pipelined parent run root as the third argument.

```bash
bash synth/dc_fm_openroad/run_native_imem_branch.sh "$original_imem" "$closed_slot" \
    "$prefetch_run" "$run/branch"
```

### KV clock groups at 2 ns

[Grouped KV result](native_kv_pipe_group.json). Moving only the seven
worst launch registers shifted the critical paths to other codeword
bits. That trial gave SS setup −174.7589 ps and hold −5.8362 ps.
We kept the two-cycle architecture and grouped all 576 codeword
registers by location into 59 local groups of up to 16 sinks. The
64 macros and eight other registers retained their clock connections.
After hold repair and a new global route, all 648 sink paths traced
back to the same clock. The 448 padding pins passed the tie audit.

| Standard cells | Setup, ps | Hold, ps | Nonpositive paths | Slew / cap | Overflow |
| --- | ---: | ---: | ---: | ---: | ---: |
| TT | +528.3487 | +52.0449 | 0 | 0 / 0 | 0 / 0 / 0 |
| SS | +10.9442 | +45.2176 | 0 | 0 / 0 | 0 / 0 / 0 |

Default-delay VCS checked 1,536 writes and 1,536 reads across 512
rows, matching all 786,432 payload bits. Flipping the first write
failed at row zero. The compiler emitted 102 TFIPC warnings for clock
load cells. The netlist passed without SDF. The small SS setup margin
comes from estimated global-route parasitics, with the same predictive
TT SRAM table at both standard cell corners. It requires rechecking
after detailed routing. This is an isolated KV_PIPE partition, separate
from the one-cycle KV in the assembled cluster.

In the prepared profile, start from the clock-repaired 2 ns checkpoint.

```bash
OR_CPUS=38-39 bash "$flow/kv_pipe/group.sh" \
    "$run/kv_route/repaired/native_kv" "$run/kv_grouped"
```

## Routed storage in the cluster netlist

The [assembled hierarchy](native_memory_bind.json) contains 182
definitions, 15,484,889 standard cells and 944 SRAM instances. Its
parent is the [prefetch map](native_prefetch_asap7.json). Each storage
subtree uses a gate export from global routing. The script checks the
source digest, the routed exports, directions, vector widths, named
connections and every hierarchical path before replacing any boundary.
The extra write AGU definition on chip seven west matches the shared AGU
byte for byte after renaming. Renaming these definitions also reproduces
the entire MEM wrapper. All sixteen instances can therefore use the same
regular MEM export.

| Gate export | Instances | SRAMs each | Total |
| --- | ---: | ---: | ---: |
| IMEM including the new clock branch | 1 | 512 | 512 |
| Paired CFG | 1 | 80 | 80 |
| Single-cycle KV with hold repair | 1 | 64 | 64 |
| LPU MEM with replicated selects and wrapper controls | 16 | 16 | 256 |
| Kernel storage | 8 | 4 | 32 |

The default cluster still consumes one-cycle KV. The separate two-cycle
implementation changes the instruction schedule and cannot be substituted
by pin compatibility alone. All eight inner ICUs remain present.
VCS vlogan analyzed the full composition and the original predictive gate
models with no errors or warnings.

A separate [VCS build](native_memory_link.json) elaborated the full
`groq_native_cluster` top and linked an executable on rgsver (node02).
With CPUs 38–39, -j1 and a 10 GiB per-process virtual address limit,
VCS X-2025.06-SP1 reported 1135.478, 231.065 and 2.670 CPU seconds for
compilation, elaboration and linking respectively. The audit matches
all 228 TFIPC messages to clock loads with connected A and open Y
against the predictive cell definitions. VCS also reported port
coercion to inout without naming the ports. That notice remains open.
This build had no stimulus or SDF. The numerical comparisons are RTL
tests. Logic between the routed storage blocks still needs placement,
routing and timing analysis.

```bash
python3 -B synth/dc_fm_openroad/native_memory_bind.py \
    "$cluster/groq_native_cluster_mapped.v" "$branch/route/composed.v" \
    "$params/routed_netlist.v" "$kv_hold/routed_netlist.v" \
    "$lmem_wrapper/routed_netlist.v" "$kernel/routed_netlist.v" "$run/bound" \
    > "$run/bound.json"
cells="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
cd "$run/bound"
vlogan -full64 -sverilog +define+SYNTH_ASAP7_SRAM \
    "${cells}"_{AO,INVBUF,OA,SIMPLE}_RVT_TT_201020.v \
    "${cells}_SEQ_RVT_TT_220101.v" "$ASAP7_PDK/verilog/fakeram7_2048x39.v" \
    groq_native_cluster.v
```

Continue in the same analysis directory with `REPO` set to the checkout.

```bash
ulimit -v 10485760
export TMPDIR="$PWD" TMP="$PWD" TEMP="$PWD" MAKEFLAGS=-j1
vcs -full64 -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" -j1 \
    -top groq_native_cluster -o simv_bound >link.log 2>&1
test -x simv_bound
python3 -B "$REPO/synth/dc_fm_openroad/native_memory_link.py" \
    "$PWD" "$ASAP7_PDK" groq_native_cluster.v
```

## LPU MEM clock groups

The [two reroutes](native_lmem_group.json) start from the replicated
wrapper checkpoint in [Memory hold repair](#memory-hold-repair).
The mapped logic, sixteen macros, 2 ns clock and 200 ps I/O budgets
stay fixed. The first ECO assigned 1,144 sinks to 88 local groups,
legalized the cells and repaired hold. Two launch registers still
dominated SS setup. Reconnecting `drv_local_sel_0_7` and
`u_rd_agu/_1545_` to earlier branches shifted the worst path to SRAM
read bit 14 in bank 2, submacro 1, through ECC to `stream_out_data[74]`.

| Standalone LPU MEM | TT setup / hold (ps) | SS setup / hold (ps) | SS nonpositive setup paths |
| --- | ---: | ---: | ---: |
| Replicated wrapper | +327.34 / +42.42 | −216.22 / +31.92 | 160 |
| Local clock groups | +401.48 / +55.68 | −115.01 / +16.03 | 37 |
| Two launch branches | +395.63 / +55.68 | −96.44 / +16.03 | 33 |

Both reroutes have zero slew and capacitance violations and zero GRT
overflow. All 1,889 flop and 16 macro clocks trace to the input through
noninverting buffers. All 64 uncovered endpoints are address or data
padding pins driven by tie-low cells. Default-delay VCS X-2025.06-SP1
checked 4,096 words, 524,288 bits and 144 SECDED cases per export. A
flipped write failed at row zero on both. Each compile emitted 102
warnings. OpenROAD emitted 20 STA-1212 warnings per reroute. These
are predictive global-route estimates with the same TT SRAM tables
under both standard-cell corners. The previously linked cluster still
uses the replicated wrapper. No SDF or parent timing is implied.

```bash
flow="$REPO/synth/dc_fm_openroad"
bash "$flow/run_native_lmem_group.sh" "$wrapper" "$run/group" group
bash "$flow/run_native_lmem_group.sh" "$run/group/native_lmem" "$run/launch" launch
python3 -B "$flow/native_lmem_receipt.py" "$wrapper" \
    "$run/group/native_lmem" "$run/group/gate" group
python3 -B "$flow/native_lmem_receipt.py" "$run/group/native_lmem" \
    "$run/launch/native_lmem" "$run/launch/gate" launch
```

## Outer comparison inventory for the registered fetch pipeline

The proof preparation and checker were exercised on rgsver (node02).
Two independent preparations produced the same ordered input hashes,
including the nine SVFs and the outer DC export with SHA-256
`f330785607a1c741be123b36912211c1de6322f19a0a328cac5a9ac4f7655098`.
The checker derives its expected population before inspecting any
new passing report.

| Population | Count |
| --- | ---: |
| Prior original pairs | 86,765 |
| Retired independent ICU cells | −872 |
| Registered fetch and issue cells | +1,217 |
| New original pairs | 87,110 |
| Arithmetic operator and matrix word cut sources | 6,144 + 1,024 |
| Initial count before accounting for unused issue bits | 94,278 |
| Unconsumed issue registers with only local feedback | −852 |
| Integrated compare points | 93,426 |

The initial 87,110 original pairs include 70,201 black-box pins, 16,714 cells
and 195 ports. The new IMEM keeps the 32 page flops and the 27,136
memory input pins. Every cut source requires its own passing pair.
The checker reproduced the prior 93,933-point result from archived
reports, rejected that report against the new population and rejected
a single changed register name even with the old count intact. These
are checker tests. The [completed proof](#registered-fetch-cluster-equivalence) also
checks which standalone outputs are observed by the cluster. The proof uses class.db and SRAM contracts.

```bash
flow="$REPO/synth/dc_fm_openroad"
NATIVE_PREPARE_ONLY=1 bash "$flow/run_native_prefetch_outer_fm.sh" \
    "$old_outer" "$linked_tiers" "$imem_dc" "$run/prepare"
python3 -B "$flow/test_native_prefetch_population.py" "$old_outer" "$run/prepare"
bash "$flow/run_native_prefetch_outer_fm.sh" \
    "$old_outer" "$linked_tiers" "$imem_dc" "$run/outer"
python3 -B "$flow/native_prefetch_population.py" "$old_outer" "$run/outer"
```

## Native row register file

The [first route](native_rows.json) uses the actual 42,789-cell definition
from the [linked gate cluster](native_memory_link.json). The extractor
checks the source hash, 50 instance sites and 8,192 flops, and renames
only the module for standalone implementation. The 12 narrower packed
row blocks have a different definition. One routed view does not account
for placement or wiring of all 50 instances in the parent.

OpenROAD v2.0-17598-ga008522d8 on rgsver (node02, CPUs 38–39, 7 GiB
container limit) placed the block in a 124.2 µm square. With a 2 ns
clock and 200 ps I/O delays, estimates after global route were as follows.

| Corner | Setup (ps) | Hold (ps) | Nonpositive setup / hold |
| --- | ---: | ---: | ---: |
| TT | +355.0019 | +65.2779 | 0 / 0 |
| SS | −36.9466 | +34.9186 | 14 / 0 |

The worst path runs from `rd_i[0]` to `data_o[423]`. Slew failed at
562 pins. Capacitance and GRT overflow counts were zero. OpenROAD
issued 20 STA-1212 warnings and one RSZ-0065 wire length warning.
All 8,192 flop clocks trace to the root through six buffer levels.
The setup coverage report is empty. The LEF and both Liberty models
agree on 537 inputs and 512 outputs. Each timing model has 532
setup/hold pairs, 512 clock-to-output arcs and 2,048 combinational arcs
for the read index. These abstracts have no power grid or extracted
detail-route parasitics.

VCS X-2025.06-SP1 replayed all 16 rows at default gate delays without
SDF. The test initializes the file, walks each 32-bit write mask and
exercises simultaneous reads and writes for every address pair.
All 544 comparisons (278,528 bits) passed. A flipped write was caught
on the first read. The checker classified 400 TFIPC warnings on clock
load instances with only the input connected.

```bash
flow="$REPO/synth/dc_fm_openroad"
bash "$flow/run_native_rows.sh" "$bound/groq_native_cluster.v" "$run/rows"
python3 -B "$flow/native_rows_receipt.py" "$run/rows"
```

### DC names at the new IMEM boundary

The new IMEM DC export applies `change_names` to internal instance
names while the surrounding hierarchy retains the original spelling.
In the pre-match reports the 512 implementation paths use names such
as `imem/banks_0__bank/hard_depth_0__width_0__ram`. The validator
generates the exact expected instance name for each slot, depth and
width. It preserves memory pin bus indices and checks for name
collisions. The original outer proof continues to require its original
names.

On node02 the independent [DC path test](../synth/dc_fm_openroad/test_native_prefetch_names.py)
identified all 1,249 sequential instances and 512 RAMs with 53 input
pins each. The pre-match box inventory matched 769 instances per side.
A copy with one bank pointing to the wrong depth was rejected.
All 7,168 reported cut sources matched the declared bindings. Run this
check after the pre-match and cutpoint reports have been written.

```bash
python3 -B "$flow/test_native_prefetch_names.py" "$old_outer" "$run/outer"
```

This checks the point inventory only. The first outer run reached the
2 h 10 min limit during matching (FM-523), after processing SVF.

## Row register file buffer repair

The [repaired 2 ns block](native_rows_repair.json) uses the same row
cells and floorplan as the [first route](#native-row-register-file).
Slew failures initially clustered on 21 write enables with 64 loads
each and three input nets. Local buffering on all 81 such enables
and three inputs reduced the failure count to 16, all on another
input. The final reroute buffers that input as well and shortens two
non-inverting branches of the read-index tree. An early failed attempt
used an unavailable BUFx16 master. The replay checks that each requested
master exists before instantiation and uses BUFx16f on the write enables.

| Standalone register file | TT setup / hold (ps) | SS setup / hold (ps) | SS setup misses | Slew |
| --- | ---: | ---: | ---: | ---: |
| First route | +355.00 / +65.28 | −36.95 / +34.92 | 14 | 562 |
| 84 additional buffers, one shortened branch | +369.12 / +65.28 | −29.46 / +34.92 | 6 | 16 |
| 85 additional buffers, two shortened branches | +440.29 / +65.28 | +60.42 / +34.92 | 0 | 0 |

The final export passed hold, capacitance and global routing overflow
checks. It has the same clock, port constraints and arc inventory.
A separate structural check traced through transparent buffers and
compared 145,834 labeled connections including the block outputs.
It found no logic connectivity change. VCS X-2025.06-SP1 matched all
544 reads and detected the flipped write at step zero. The 400 clock
load warnings and 20 library STA-1212 warnings remain. Both ECOs ran
serially on node02 using CPUs 38–39 with a 6 GiB OpenROAD container
limit. Results apply to the standalone GRT view without SDF, PDN,
detailed routing or parent timing.

```bash
flow="$REPO/synth/dc_fm_openroad"
bash "$flow/run_native_rows_repair.sh" "$run/rows" "$run/repaired"
python3 -B "$flow/native_rows_receipt.py" "$run/repaired"
python3 -B "$flow/native_rows_buffers.py" "$run/rows/routed_netlist.v" \
    "$run/repaired/routed_netlist.v"
```

## LPU MEM east-side read ports

The [2 ns route](native_lmem_east.json) builds on the two launch
branches in [LPU MEM clock groups](#lpu-mem-clock-groups). Output
bit 74 crossed almost the entire block to reach the west side.
Moving bits 64 through 95 to the east side allowed 63 unbranched
buffers to be removed. The script checks the old launch nets and
each buffer chain before reconnecting it. The last SS miss was on
`ecc_double_err`. Moving the combining gate and output driver
shortened the trip from the high word back to the east edge.

| GRT step at 2 ns | TT setup / hold (ps) | SS setup / hold (ps) | SS nonpositive setup paths |
| --- | ---: | ---: | ---: |
| Grouped clocks and two launch taps | +395.63 / +55.68 | −96.44 / +16.03 | 33 |
| East outputs and one AGU tap | +450.17 / +55.68 | −33.46 / +16.03 | 8 |
| Three more launch adjustments | +449.58 / +55.68 | −29.50 / +16.03 | 1 |
| ECC output placement | +459.71 / +55.68 | +3.77 / +16.03 | 0 |

All four timing checks have positive slack on the last export. Slew,
capacitance and global routing overflow are zero. An independent
structural check compared 72,797 labeled connections after tracing
transparent buffers. It also checked the 32 new M4 pin positions and
spacing against the signal pins. All 1,889 register clocks and 16 SRAM
clocks trace to the root. The 64 uncovered SRAM pins are individually
tied low. Default-delay VCS X-2025.06-SP1 checked 4,096 words (524,288
bits) and 144 SECDED cases, and rejected the flipped write at row zero.
VCS reported 102 warnings and OpenROAD reported 20 STA-1212 warnings.

These are standalone estimates from OpenROAD global routing on node02
(CPUs 38–39, 6 GiB container limit). The SS standard cells still use
the TT SRAM table. **The 3.77 ps setup margin is small.** Changes to
the parent wiring, parasitics or macro models can consume it. No parent
routing, detailed routing, SDF or foundry signoff is included. The
previously linked gate executable predates these pin changes.

```bash
flow="$REPO/synth/dc_fm_openroad"
bash "$flow/run_native_lmem_group.sh" "$run/launch/native_lmem" "$run/east" east
python3 -B "$flow/native_lmem_receipt.py" "$run/launch/native_lmem" \
    "$run/east/native_lmem" "$run/east/gate" east
```

## Reusable block views at 2 ns

A fresh OpenROAD process read [three abstract LEFs and six Liberty models](native_views_2ns.json)
together with the ASAP7 technology LEF. The import completed without
warnings or errors. Signal names and directions, constraints and timing
arc sets were checked before import. Clock and signal pin counts below
exclude VDD and VSS.

| Definition | Inputs | Outputs | Setup / hold pairs | Combinational arcs | Clock-to-output arcs |
| --- | ---: | ---: | ---: | ---: | ---: |
| LPU MEM | 594 | 152 | 447 | 10,236 | 151 |
| Two-cycle KV | 525 | 514 | 523 | 2 | 514 |
| 16 × 512-bit register file | 537 | 512 | 532 | 2,048 | 512 |

The two memory views were rerouted from frozen placements with the
original 2,000 ps clock and 200 ps I/O delays. Their final Verilog
exports were byte-identical to the gate-tested exports. The four
reported slacks per block were also identical. The SS setup margins
are +3.7707 ps for LPU MEM and +10.9442 ps for two-cycle KV.
The views use the same TT SRAM timing at both standard cell corners.
The two-cycle KV view requires its matching schedule. Reading the
abstracts together does not bind them to a parent. There is no PDN,
post-detail-route extraction or inter-block STA in this test.

```bash
flow="$REPO/synth/dc_fm_openroad"
bash "$flow/run_native_memory_view.sh" "$run/east/native_lmem" "$run/mem_2ns" 2000
bash "$flow/run_native_memory_view.sh" "$kv_group/native_kv" "$run/kv_2ns" 2000
bash "$flow/run_native_views_2ns.sh" "$run/mem_2ns/native_lmem" \
    "$run/kv_2ns/native_kv" "$run/repaired" "$run/reload"
```

Omitting the final period argument on the first two commands retains
the earlier 2.25 ns operating point.

## Registered fetch cluster equivalence

**Formality X-2025.06 returned Verification SUCCEEDED for the integrated
outer logic.** The [hierarchy receipt](native_prefetch_hierarchy.json)
binds the new outer proof to the 1,607-definition DC class.db assembly.
The proof uses the one-cycle KV schedule. A separate check regenerated
the archived ten-boundary receipt from the original reports and gates.
The new proof replaces its outer entry. The nine lower boundaries use
the previously verified implementations. The [DMA check](native_dma_replay.json)
covers the retained DMA partition. No point counts are added across
overlapping scopes.

| New outer comparison | Passed |
| --- | ---: |
| DFF plus DFF0 | 11,254 + 4,608 |
| Black-box inputs | 70,201 |
| Output ports | 195 |
| Arithmetic operator and matrix writeback sources | 6,144 + 1,024 |
| Total | **93,426** |

There were zero failed, aborted, unverified or unmatched compare points.
The run selected no subset and had no user exclusions. Formality
separately reported 1,040 constant registers outside comparison and
56 unmatched unread reference points. The 944 SRAM instances use
black-box contracts. This result covers hierarchical RTL to DC logic.
It does not prove SRAM internals or equivalence of ASAP7 gate ECOs.

### Why the standalone and integrated counts differ

The [visibility check](../synth/dc_fm_openroad/native_prefetch_visibility.py)
expands all 1,152 bits at the DC parent connection, including 16 trace
bits. The parent reads 140 bits. The ICU uses 180 bits for control and
drain, of which 20 are shared with the parent. That leaves 300 observed
bits and 852 unconsumed issue registers. For each unconsumed register
the checker verifies a unique open wire in the parent and the DC
register's local hold feedback and gated slot output. These bits remain
covered by the separate 29,580-point IMEM proof. No don't-verify
directives were introduced. The SVF changed the reference instance
names to match the gate names. The audit checks 769 instances per
side before and after this change and every final point pair.

### Run conditions and replay

The rgsver run used CPU 37, one worker and a 25 GiB virtual memory
limit. Formality reported 20,955 MB peak, 13,991.8 CPU seconds and
14,595 seconds elapsed. SVF processing accepted 1,684 directives and
rejected 294. The first match hit FM-523 and saved a session, with
SVF checksum warnings. The same process continued into verify, reused
the processed SVF and reached 100% with 93,426 passing points. The
final reports and the input manifests were checked again after exit.
To reproduce, use the [original composition check](#hierarchical-logic-equivalence)
to generate `base_proof.json`, then follow the [new outer run](#outer-comparison-inventory-for-the-registered-fetch-pipeline).

```bash
python3 -B "$flow/native_prefetch_visibility.py" "$run/outer/outer.v"
python3 -B "$flow/native_prefetch_hierarchy.py" "$run/base_proof.json" \
    "$old_outer" "$linked_tiers" "$imem_dc" "$run/outer"
```

## Routed leaf coverage after rebinding

The [second assembly](native_cluster_rebind.json) replaces the LPU memory
definition at 16 sites and the 16 × 512-bit row file at 50 sites.
The other 180 definitions match the previous gate build byte for byte.
The checker verifies the two route exports, declaration widths, named
connections, recursive multiplicities and the SHA-256 of each retained
module. Rebuilding from the original composition produced the same
539 MiB netlist and hierarchy inventory.

| Routed definition | Uses | Standard cells per use | SRAMs per use |
|---|---:|---:|---:|
| LPU memory | 16 | 26,287 | 16 |
| Row file | 50 | 48,416 | 0 |
| Registered IMEM including eight slots | 1 | 102,181 | 512 |
| Parameters | 1 | 11,876 | 80 |
| One-cycle KV | 1 | 19,999 | 64 |
| Matrix kernel storage | 8 | 68 | 4 |

These subtrees account for 2,975,992 of 15,767,055 standard-cell
instances and all 944 predictive SRAMs. The remaining 12,791,063 cells
and the connections between blocks still need physical implementation.
The 2 ns checks on LPU memory and the row file apply to their standalone
global routes. The one-cycle KV and IMEM parents retain timing
violations. The optional two-cycle KV requires a different schedule
and control logic and is excluded here.

VCS X-2025.06-SP1 on rgsver (node02) analyzed the updated netlist and
six predictive models in 158.582 CPU seconds with affinity 38–39 and a
10 GiB per-process address space limit. The commands below start from
the first assembly and the two verified route directories. Set all
paths to absolute paths before changing directories.

```bash
flow="$REPO/synth/dc_fm_openroad"
python3 -B "$flow/native_cluster_rebind.py" "$run/bound/groq_native_cluster.v" \
    "$east/native_lmem/routed_netlist.v" "$repaired/routed_netlist.v" \
    "$run/rebound" > "$run/rebound.json"
cd "$run/rebound"
export TMPDIR="$PWD" TMP="$PWD" TEMP="$PWD" MAKEFLAGS=-j1
cells="$ASAP7_PDK/verilog/stdcell/asap7sc7p5t"
models=("${cells}"_{AO,INVBUF,OA,SIMPLE}_RVT_TT_201020.v \
    "${cells}_SEQ_RVT_TT_220101.v" "$ASAP7_PDK/verilog/fakeram7_2048x39.v")
sha256sum groq_native_cluster.v "${models[@]}" >inputs.sha256
vlogan -full64 -sverilog +define+SYNTH_ASAP7_SRAM \
    "${models[@]}" groq_native_cluster.v >vlogan.log 2>&1
sha256sum --quiet -c inputs.sha256
```

The [full gate build](native_cluster_link.json) used the same host,
affinity and limit with one compilation worker. VCS reported 715.241 s
to compile, 138.578 s to elaborate and 1.842 s to link in CPU time.
All 628 TFIPC messages refer to A-connected, Y-open clock loads. The
row definition accounts for 400 messages, and the previous five module
counts are unchanged. The audit checks each model hash and module count
and reproduces the first build's receipt. VCS still emits one unnamed
inout coercion notice. The [separate diagnostic link](#gate-output-direction-audit) resolves it to 458 outputs. The executable was built without SDF and no
model stimulus was run on this full gate composition.

```bash
vcs -full64 -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" -j1 \
    -top groq_native_cluster -o simv_bound >link.log 2>&1
test -x simv_bound
sha256sum --quiet -c inputs.sha256
python3 -B "$flow/native_memory_link.py" "$PWD" "$ASAP7_PDK" groq_native_cluster.v
```

## Native MXM implementation boundary

We extracted the 445,256-cell 16 × 16 MXM from the
[rebound cluster](native_cluster_rebind.json) on rgsver (node02).
Each instance has 345,928 local standard cells and 256 instances of
the same 388-cell signed multiplier. The 16 instances account for
7,124,096 cells before physical changes.

The [structural check and functional replay](native_mxm_reuse.json)
cover three module definitions. Fourteen instances use the same
definition. A fifteenth has an identical body after removing the
module name. On chip 0 east, 4,376 cell records differ. Comparing
345,928 local cells and 256 child instances resolves the difference
with a permutation of 1,460 internal scalar wires and 1,168 input
swaps on seven cell types. The checker preserves assignments, ports,
pin names outside those swaps and instance multiplicities. VCS checked
both input orders through all 64 four-state triples with the exact TT
models. This permits reuse at the logic level. Swapped inputs may
have different pin delays.

VCS X-2025.06-SP1 compared the common mapped MXM against
`groq_mxm_slice` for 320 clocks across the five precision codes 0–4.
All 663 output bits matched on every cycle, including 180 valid
cycles. This covers 212,160 comparisons with background writes, bank
swaps, bubbles, zero gating, clear and accumulator preload. A separate
activation corruption failed at mode 0, cycle 18. The reference is
RTL. This checks gate fidelity, without independently evaluating
floating-point accuracy. The functional clock was 20 ns without SDF.
The compiler flagged three output ports with PCTIO-L
(`active_bank_o`, `accum_vec_o` and `zero_skip_gate_mask_o`).
This result covers the mapped input to OpenROAD. It gives no timing
credit to the 16 sites in the parent.

The extraction and OpenROAD launcher writes `mxm.v` before physical
design. The following checks use that input, with a single VCS build
worker and CPUs 38–39. The physical run uses CPUs 21 and 37 with
an 11 GiB container limit and a 2 ns clock. All paths are absolute.

```bash
flow="$REPO/synth/dc_fm_openroad"
cluster="$run/rebound/groq_native_cluster.v"
OR_CPUS=21,37 bash "$flow/run_native_mxm.sh" "$cluster" "$run/mxm"
export OR_CPUS=38-39
bash "$flow/run_native_mxm_reuse.sh" "$cluster" "$run/mxm/mxm.v" "$run/reuse"
bash "$flow/run_native_mxm_gate.sh" "$run/mxm/mxm.v" "$run/gate"
python3 -B "$flow/native_mxm_gate_receipt.py" "$run/gate" "$run/mxm/mxm.v"
```

## Gate output direction audit

A second full-cluster link on rgsver (node02) used `-notice`
with the same netlist and model hashes. The [diagnostic
build](native_cluster_coercions.json) succeeded, with 458 PCTIO-L
messages and the same 628 clock-load warnings. The 458 refer to
output declarations across 146 definitions. VXM lanes account for
384 and LPU wrappers for 48. These counts refer to definitions,
before expansion into repeated instances.

The audit verifies the exact header line and port declaration for
each message. It classifies local pin uses by the referenced module
or standard-cell declaration, examines both sides of each assignment,
and checks the total number of uses against the original text. All
6,125 affected bits have one direct driver within their declaring
module. Of these, 3,791 also have a local read. This check does not
rule out additional drivers in a parent or establish the behavior
of resolved nets in a full gate simulation. All diagnostics remain
visible. A standalone MXM compilation has a different elaboration
context and its three messages are recorded separately.

Run the source analysis in a clean directory as in the preceding
assembly, then request the expanded messages at link time.

```bash
vcs -full64 -notice -cc "${VCS_CC:-gcc}" -cpp "${VCS_CXX:-g++}" -j1 \
    -top groq_native_cluster -o simv_bound >link.log 2>&1
test -x simv_bound
sha256sum --quiet -c inputs.sha256
python3 -B "$flow/native_cluster_coercions.py" "$PWD" "$ASAP7_PDK" groq_native_cluster.v
```

## Missing pin routes invalidate timing

A routing sensitivity run on the registered IMEM parent raised the
minimum signal layer to M6 and used M8–M9 for clocks. OpenROAD
v2.0-17598-ga008522d8 on node02 reported zero global routing overflow
and an empty electrical violation file. It also printed 1,000
GRT-0026 messages before suppressing additional missing pin warnings.
The warnings concern routes to cell pins. Repeated messages can
refer to the same pin. These parasitics cannot establish timing or
electrical compliance, so all slack and limit figures from that run
are excluded.

The [regression](native_missing_routes.json) used one CPU (38) and a
10 GiB limit for the rejected route. The native SRAM report reader
now rejects a missing pin route even if the tool completed. It still
reproduces the accepted clock branch report with its negative slacks
and 2,661 slew violations. The original gate export matches both run
directories byte for byte. Identical gates alone cannot validate the
route.

```bash
python3 -B "$flow/test_native_missing_routes.py" "$ASAP7_PDK" \
    "$branch/route" "$disconnected/route"
```

## IMEM routing over slot interiors

The [new parent global route](native_imem_trunks.json) retains access
from M2 and uses M2–M9 for signals and M4–M9 for clocks. Each slot
reserves M2–M7 over its interior with a 4 µm perimeter for pin access.
OpenROAD placed 48 routing obstructions and reported actual usage on
both upper layers. No gate or placement change was required. The
parent and composed Verilog exports are byte-identical to the
[register branch run](#imem-register-clock-branch).

| Same post-CTS placement at 2 ns | TT setup ps | TT hold ps | SS setup ps | SS hold ps | Slew / cap |
|---|---:|---:|---:|---:|---:|
| Earlier branch | −4522.2432 | −1772.0908 | −6163.4409 | −2157.6260 | 2661 / 0 |
| Reserved slot interiors | −3235.9792 | −1114.6281 | −4664.7432 | −1367.4744 | 542 / 0 |

Two independent global routes reproduced these metrics. The logs
showed zero overflow, no missing pin routes and 20 STA-1212 warnings.
The nine constant endpoints remain separately checked. Worst SS
setup now ends at `slots_o[892]`. The worst hold path starts at
`data_i[38]` and ends at slot 1. Both corners still miss timing.
This uses estimated global-route RC, the original 200 ps interface
delays, and the same TT SRAM timing table at both logic corners.

The full-depth VCS replay passed 262,144 slot reads, 15 delay cases
and 128 stalls with default delays. The negative run detected the
flipped write at row 0, slot 0. No SDF was applied. The low-layer
reservation is optional to preserve the original experiment.

```bash
OR_CPUS=38 OR_IMEM_TRUNKS=1 bash synth/dc_fm_openroad/run_native_imem_branch.sh \
    "$original_imem" "$closed_slot" "$prefetch_run" "$run/trunks"
```

## Native LPU boundary specialization

The [pin inventory](native_lpu_ports.json) is for the optional
physical hierarchy derived from the rebound gate build. Each LPU is
instantiated once in the eight-chip parent. We moved 33,079 tied
input bits inside each LPU using their exact literals, retained the
internal output nets and removed 33,057 output bits with no parent
read. Port names alone would give a wrong result. In particular the
parent reads west data [14335:14208], west valid [111] and east
valid [112] from nets whose names end in `unused`.

| Per LPU | Source | Physical interface |
|---|---:|---:|
| Inputs including clock and reset | 34,834 | 1,755 |
| Outputs | 34,721 | 1,664 |
| Total bits | 69,555 | 3,419 |
| Total across eight sites | 556,440 | 27,352 |

The independent checker starts with the original parent connections.
It matches each retained source and width, every constant and each
consumer slice against the generated boundary. It compares the
original LPU bodies after declaration removal, all parent logic
outside the eight pin lists and the rest of the netlist byte for byte.
The 15,767,055 standard cells and 944 SRAMs are unchanged before
physical tie insertion. The check rejects a shifted data bus, both
wrong valid bits, a changed sleep tie and an added reader of a
discarded bus. This is a structural check on the frozen map. The
class.db proof and the program replay apply to the original RTL.
The pin reduction gives no timing, area or routing result by itself.

```bash
flow="$REPO/synth/dc_fm_openroad"
old="$run/rebound/groq_native_cluster.v"
new="$run/partitioned/groq_native_cluster.v"
python3 -B "$flow/native_lpu_ports.py" "$old" "$run/partitioned"
python3 -B "$flow/native_lpu_ports_check.py" "$old" "$new"
python3 -B "$flow/test_native_lpu_ports.py" "$old" "$new"
```

The [specialized full-cluster build](native_lpu_ports_link.json) on
rgsver (node02) completed VCS source analysis, compilation, elaboration
and linking. With X-2025.06-SP1, CPUs 38–39, one worker and a 10 GiB
per-process address space limit, the last three phases took 1166.450,
263.936 and 3.062 CPU seconds. All 458 PCTIO-L module and port pairs
match the full-width build. The 6,125 direct output driver counts,
3,791 locally read bits and 628 TFIPC clock loads are unchanged.
No gate stimulus or SDF was used. For replay, use the source analysis
and diagnostic link above in a clean build directory with `$new`
as the gate input to both vlogan and `native_cluster_coercions.py`.

## Eight LPU floorplans

OpenROAD v2.0-17598-ga008522d8 on rgsver (node02) imported all
[eight LPU hierarchies](native_lpu_floorplans.json) separately.
The source is the same [narrowed cluster](native_lpu_ports_link.json)
that linked in VCS. Each import includes two mapped MXM slices and
uses two 243 × 389.88 µm LPU MEM blocks with the [2 ns LEF and both
Liberty views](native_views_2ns.json). The West block faces inward in
R0 and the East block in MY. Each memory has 746 connected signal
terminals. The 16 blocks represent 256 of the cluster's 944 SRAMs.
Their internal cells are excluded from the following counts.

| Eight independent databases | Count |
|---|---:|
| Standard cells before tie insertion | 10,503,723 |
| Added TIEHI / TIELO | 358,540 / 804,572 |
| Standard cells in the eight exports | 11,666,835 |
| Signal pins on the eight LPU boundaries | 27,352 |
| Missing scalar cell pin connections | 0 |

The importer checks each source hash, master count and memory
location. The export audit checks every scalar instance against
the actual TT model's port list, both memory interfaces and the
per-site SDC with 1,753 data inputs and 1,664 outputs at 200 ps,
2 ns clocks and functional reset. Each run reported 20 STA-1212
warnings. These are initial 864 × 864 µm floorplans with fixed
memories. The standard cells and IO pins still need placement.
The dimensions are a design choice, with no claim of routability,
timing closure or power grid completion. The eight dies are separate
partition work areas. Their areas must not be summed as a chip PPA.

The runs used one 14 GiB container at a time on CPUs 38–39 and one
export audit worker sharing that affinity or CPU 37. The script writes
the database, SDC, Verilog, master inventory and source hashes in each
new directory.

```bash
flow="$REPO/synth/dc_fm_openroad"
for chip in {0..7}; do
    out="$run/lpu$chip"
    OR_CPUS=38-39 bash "$flow/run_native_lpu_floorplan.sh" \
        "$run/partitioned/groq_native_cluster.v" "$mem_view" "$chip" "$out"
    python3 -B "$flow/native_lpu_audit.py" "$out" "$ASAP7_PDK" > "$out/audited.json"
done
```

## Physical interfaces for the native cluster

The [signal audit](native_cluster_interfaces.json) compares the original
VCS-linked gate definitions against individual LEF pin names, bus indices
and directions. The 17 remaining Verilog definitions expand to 2,287,340
parent standard cells and 69 block instances, before materializing ties.

| Boundary | Copies | Input bits per copy | Output bits per copy |
|---|---:|---:|---:|
| ID-specific LPU | 8 | 1,755 | 1,664 |
| Row register file | 50 | 537 | 512 |
| Registered IMEM | 1 | 166 | 1,195 |
| CFG | 1 | 340 | 1,536 |
| One-cycle KV | 1 | 525 | 514 |
| Matrix kernel | 8 | 158 | 144 |

All **86,494 signal terminals** matched. The LEF exporter read each LPU's
own database, placed 1,710 M4 pins on the west edge and 1,709 on the east
edge at 480 nm pitch and wrote the resulting database. The checker
reconstructs the dictionary order used for placement, independent of LEF
record order. The eight geometries are byte-identical before renaming.
Each chip retains its own master name and internal constants. The remaining
blocks use the previously measured global-route geometry. This comparison
checks interfaces only. It supplies no timing for the LPUs or parent wires.

For a replay, set `imem_db`, `params_db`, `kv_db` and `kernel_db` to the
four global ODBs identified by the receipt, and `rows_lef` to the 2 ns row
view. Use the eight floorplans from the preceding section. The examples
use fresh output directories.

```bash
flow="$REPO/synth/dc_fm_openroad"
for chip in {0..7}; do
    OR_CPUS=38 bash "$flow/run_native_physical_abstract.sh" \
        "$run/lpu$chip/floorplan.odb" groq_native_lpu "$run/pin$chip"
done
for name in imem params kv kernel; do
    var="${name}_db"
    OR_CPUS=38 bash "$flow/run_native_physical_abstract.sh" \
        "${!var}" "groq_native_$name" "$run/pin_$name"
done
net="$run/partitioned/groq_native_cluster.v"
views=("$rows_lef" "$run"/pin_{imem,params,kv,kernel} "$run"/pin{0..7})
mkdir "$run/cut"
python3 -B "$flow/native_cluster_lefs.py" "$run/cut/lef" "${views[@]}" > "$run/cut/masters.json"
python3 -B "$flow/native_cluster_physical.py" "$net" "$run/cut/parent.v" > "$run/cut/counts.json"
python3 -B "$flow/native_cluster_interfaces.py" "$run/cut" "$net" > "$run/cut/audited.json"
```

## ASAP7 SRAM simulation matrix after fetch changes

All four suites accepted by `run.py --asap7-sram` were executed on
rgsver/node02 with VCS X-2025.06-SP1 and UVM 1.2. The [audit](native_asap7_matrix.json)
checks the two disjoint runs, all 20 raw simulation logs, compile options,
verdicts and exact fault IDs. The recorded compiler warning count and
UVM warning count are both zero for these suites.

| Suite | Passed | Expected failure |
|---|---:|---|
| native_layer | 3 | 9713 KV_HISTORY, 9714 NO_DENOM |
| chip_commercial | 7 | none |
| prog_cluster | 6 | none |
| linear_vliw | 1 | 9701 TRANSPORT |

The native run uses the [default scheduler](native_schedule_layer.json)
and one-cycle KV. Its three traces contain 374,592 fixed-point values
in total. This matrix includes those values once. The separate opt-in
KV trial and the historical 48-suite regression are excluded.
The native run used CPU 21 and the three compatibility suites ran
sequentially on CPUs 38–39 with one simulation worker. Source and SRAM
hashes were rechecked after execution.

```bash
# native_run is the directory with the native_layer replay, audit.json,
# results.tsv, lint.log and slang.log from the default schedule.
model="$ASAP7_PDK/verilog/fakeram7_2048x39.v"
python3 -B -u uvm_tb/vcs/run.py --out "$compat_run" --jobs 1 \
    --asap7-sram "$model" chip_commercial prog_cluster linear_vliw
python3 -B synth/dc_fm_openroad/native_asap7_matrix.py \
    "$native_run" "$compat_run" "$model"
```

## Native cluster parent floorplan

OpenROAD imported the **complete parent** with 508 top-level terminals
and all 69 physical blocks in one database. The [audited export](native_cluster_floorplan.json)
includes each block's instance name and bounding box in nm, the exact
parent cell inventory, all input hashes and database and netlist hashes.
This is the default one-cycle KV configuration.

- The physical cut retains 2,287,340 standard cells outside the blocks.
  Replacing Verilog constants added 34,495 TIEHI and 13,464 TIELO cells.
  The exported 2,335,299 parent cells match the predicted master counts
  and have no detached scalar pins against the TT model declarations.
- All 86,494 signal terminals have a net in OpenDB. All 69 locked boxes
  are inside the core and none overlap. The 4,320 × 3,726 µm outline
  deliberately reserves space between the two columns of LPUs for the
  other blocks. Neither available routing capacity nor clock reach has
  been established.
- This run loaded TT and SS standard-cell libraries and only geometry
  for the 13 block masters. OpenROAD reported 13 ORD-2011 missing timing
  models and 20 STA-1212 library warnings. No top-level setup, hold,
  electrical, power or routing verdict is available. Standard-cell
  placement, CTS, routing and cross-boundary timing remain open.
  The 944 underlying predictive SRAMs are accounted for in the source
  hierarchy. They are not individually placed at this parent level.

The import ran on CPUs 38–39 in a 16 GiB container. Reuse `net` and
`views` from the physical interface example.

```bash
OR_CPUS=38-39 bash "$flow/run_native_cluster_floorplan.sh" \
    "$net" "$run/parent" "${views[@]}"
python3 -B "$flow/native_cluster_floorplan_audit.py" \
    "$run/parent" "$net" "$ASAP7_PDK" > "$run/parent/audited.json"
```

## Native MXM post-CTS routing control

[OpenROAD measurements](native_mxm_control.json) cover one extracted
multiprecision slice, 256 multipliers and 445,256 mapped standard cells.
This control starts from the saved CTS database and SDC. It intentionally
performs no additional setup or hold repair. The two runs had identical
placement-estimated WNS and TNS before diverging. The 369.9 µm square
block uses a 2 ns clock, 200 ps input/output delays, propagated clocks
and M2–M7 global routing with estimated parasitics.

| Corner | Setup WNS (ps) | Nonpositive max paths | Hold WNS (ps) | Nonpositive min paths |
|---|---:|---:|---:|---:|
| TT | −1,722.2632 | 440 | −276.0893 | 2,255 |
| SS | −2,885.1711 | 1,144 | −468.0992 | 3,745 |

The 461,044 routed nets total 2,780,536 µm of wire. Overflow was
0/0/0. There were **561 slew violations** and zero capacitance
violations. All 5,557 register clocks trace to the root through 1,621
buffers. The setup coverage report was empty. All 918 timed inputs
and 663 outputs have delay constraints. The two remaining inputs are
the clock and functional reset.

At both corners the worst 100 listed max paths all start on
`prec_mode_i` and the worst 100 min paths all start on
`accum_preload_data_i`. This sample identifies the first two nets to
investigate. It does not classify every violation or establish timing
for all 16 MXM instances. The route checker reads the completed reports
and LEF independently of any later Liberty export or gate simulation.

```bash
# mxm_run is the original run_native_mxm.sh directory after post_cts.odb
# and post_cts.sdc have both been written.
OR_CPUS=38-39 bash "$flow/run_native_mxm_control.sh" "$mxm_run" "$run/mxm_control"
python3 -B "$flow/native_mxm_route.py" "$run/mxm_control" > "$run/mxm_control/grt.json"
```

### Routed MXM functional replay

The [VCS replay](native_mxm_control_gate.json) uses the exact routed
netlist digest recorded in the control above. On CPUs 38–39 of
rgsver/node02, VCS X-2025.06-SP1 compared 212,160 bits against RTL in
320 cycles, including 180 valid cycles. Flipping activation bit 0
produced the expected mismatch in mode 0 at cycle 18. The Liberty
export yielded these CPUs for 285 seconds and resumed after the test.
The compile log has 66 TFIPC warnings on dummy CTS load cells and
three PCTIO-L messages on outputs read internally. These diagnostics
are separate from the RTL regression counts.

This uses TT logic models at default model delays with a 20 ns test
clock and no SDF. The 2 ns STA violations above remain open.

```bash
netlist="$run/mxm_control/routed_netlist.v"
OR_CPUS=38-39 bash "$flow/run_native_mxm_gate.sh" "$netlist" "$run/mxm_gate"
python3 -B "$flow/native_mxm_gate_receipt.py" "$run/mxm_gate" "$netlist"
```

## Native LPU with two MXMs and two memories

The [TT/SS export](native_mxm_control_views.json) contains 918 paired
setup and hold arcs, 642 rising-edge arcs, 1,001 combinational arcs and
two clock tree paths. The parser checks both models for the same arc
multiset, all 1,583 signal pin names and directions, nonempty timing
tables and finite data. The MXM views describe the measured **failing**
control. A macro model cannot carry every internal register-to-register
path up into its parent. The block timing report remains necessary.

In the [chip 1 import](native_lpu_blocks_1.json) OpenROAD reloaded both
MXM corners together with the closed 2 ns LPU MEM views. Both east and
west MXMs and both LPU MEMs have fixed boxes inside the same 864 µm
outline. All 4,658 block signal pins have nets and the complete external
3,419-pin LEF section matches the earlier parent contract byte for byte.
The database retains 422,454 cells outside the four blocks before
133,243 ties are materialized. The scalar-pin export audit passed.
The run has 20 STA-1212 warnings from the standard-cell libraries and
no missing block libraries. The surrounding logic still needs placement,
CTS and routing. This floorplan has not replaced any routed netlist.

The script compares the exact multiplier and slice bodies after renaming
the module types. Chip 0 east is different and was rejected in a negative
test. Its [logical correspondence](native_mxm_reuse.json) cannot justify
transferring timing. The previous floorplan with mapped logic remains
available for this case.

```bash
# Use the earlier per-chip lpu.v and physical abstract directories.
chip=1
out="$run/blocks$chip"
OR_CPUS=38-39 bash "$flow/run_native_lpu_blocks.sh" "$run/lpu$chip/lpu.v" \
    "$mem_view" "$run/mxm_control" "$run/mxm_gate" "$chip" "$out"
python3 -B "$flow/native_lpu_blocks_audit.py" "$out" "$ASAP7_PDK" \
    "$run/pin$chip/block.lef" > "$out/audited.json"
```

### Seven independent four-block imports

The [per-chip receipts](native_lpu_blocks_batch.json) cover chips 1–7
using 14 matching MXM and 14 LPU MEM instances. The seven databases
contain 32,606 connected signal terminals at those internal boundaries.
Every export has 555,697 standard cells outside the four blocks, of
which 133,243 are added ties. The split between TIEHI and TIELO varies
with the chip ID. The seven floorplan ODB hashes are distinct while
the block LEF hashes match. Each import was executed separately under
a 10 GiB limit. This validates the floorplans only. Chip 0 continues
to use its original two-memory floorplan with both MXMs mapped as cells.

Repeat the preceding import and export audit for each chip from 1
through 7. Then collect the verified records with

```bash
python3 -B "$flow/native_lpu_blocks_batch.py" "$run"/blocks{1..7}
```

## Hierarchical LPU placement and clock tree

Chip 1 passed both placement legality checks with the four blocks
fixed. [The CTS receipt](native_lpu_cts.json) records the hashes of
the placement, sizing, legalization and post-CTS databases. OpenROAD
reported 34,335 inserted buffers, 102,195 affected nets and 49,785
resized instances before CTS. Clock synthesis reported 5 sinks on
`clk` at depth 5 and 34,336 on `clk_regs` at depths 19–20. The sink
figures include clock-tree loads.

The original 16 GiB run exited with status 137 after entering global
routing. The resulting checkpoint was reopened separately in an 18 GiB
container with the same TT/SS models, M2–M9 routing settings and 2 ns
propagated clock. The second run checked placement again. Both runs
reported **−5,003.0659 ps setup, −1,769.8793 ps hold and −17,549,534 ps
TNS** using placement-estimated RC. These are the overall pre-route
extrema. They do not establish routing completion or block closure.

The replay now stops the first process after the saved CTS reports.
The audit verifies that every command through those reports matches
the actual first run. It checks the SDC, checkpoint hashes, inputs and
WNS/TNS after reload. The second process continues through GRT.

```bash
OR_CPUS=38-39 bash "$flow/run_native_lpu_route.sh" "$run/blocks1" \
    "$mem_view" "$run/mxm_control" "$run/cts1"
OR_CPUS=38-39 bash "$flow/run_native_lpu_resume.sh" "$run/cts1" \
    "$mem_view" "$run/mxm_control" "$run/route1"
python3 -B "$flow/native_lpu_cts_receipt.py" "$run/cts1" "$run/route1"
```

## Hierarchical LPU 1 global routing

The [reloaded route](native_lpu_grt.json) completed on CPUs 38–39
with an 18 GiB limit. OpenROAD routed 597,257 nets with 9,766,972 µm
of wire and **0/0/0 global overflow**. The checker rejects missing pin
routes. The two MXM and two LPU MEM partitions use their measured
TT/SS block interfaces. The following results apply only to the logic
and boundary paths visible in this LPU, at 2 ns with estimated RC.

| Corner | Setup WNS (ps) | Nonpositive max paths | Hold WNS (ps) | Nonpositive min paths |
|---|---:|---:|---:|---:|
| TT | −3,013.3799 | 14,922 | −1,328.5878 | 5,009 |
| SS | −5,047.8447 | 23,717 | −1,828.0914 | 5,251 |

All 100 worst setup starts in each corner were in the **inner ICU**.
The slowest reported path was `u_icu/_12998_` to `u_vxm/_3876_`.
The worst hold path started at `imem_vliw_bundle_i[596]` and ended at
`_337133_`. The limits report contains 6,124 slew violations and two
capacitance violations, on `imem_vliw_bundle_i[210]` and `[211]`.
The standalone MXM violations remain separate. No top-level cluster
timing or detailed routing result follows from these figures.

The exported netlist has 33,621 register clock pins plus four macro
clocks. All reach `clk` through non-inverting buffers. The post-repair
depths of 36–42 buffers for registers and 19–20 buffers for macros
include the shared clock trunk and wire repair. They differ from the
per-tree CTS reports. The audit compared the exact set of 442
unconstrained endpoints with the constant-driven block terminals.
Every one is driven directly by its own TIE cell, 416 low and 26 high.
Each memory contributes 87 endpoints and each MXM contributes 134.
No exception was added to the SDC.

```bash
python3 -B "$flow/native_lpu_grt.py" "$run/cts1" "$run/route1" > "$run/route1/verified.json"
```

## Optional two-stage VXM schedule for the inner ICUs

The [LPU 1 route](native_lpu_grt.json) identified an issue-to-multiply
path inside the chip. Its SS trace includes `u_icu/_06225_`, then
`u_icu/_07206_`, then the one-stage VXM lane 0 multiplier. The pre-route
mapped gates show that these two ICU cells drive `imem_fetch_en_o[3]`
and `slice_vliw_bundle_o[542]` respectively. Bit 542 is bit 110 in
the 144-bit VXM slot, part of the stream A selector. This is distinct
from the outer eight-slot fetch controller.

The [experimental profile](native_vxm_pipe.json) enables the existing
two-stage VXM inside the eight LPUs when using the programmed linear32
transport. It keeps the issue interval at four cycles. It advances
neither the MXM result nor its VXM read. The additional VXM stage
delays the NIM send, MEM E operations, monitor, return tags and CRC
injection together. Autonomous transport retains the original offsets.

| Event relative to each activation | Default | Two stages |
|---|---:|---:|
| VXM accumulator byte read | 7 | 7 |
| NIM send | 11 | 12 |
| MEM E write / read | 23 / 24 | 24 / 25 |
| Commit / reply | 26 / 27 | 27 / 28 |

For 48 transactions the compiler moves exactly 144 nonempty 144-bit
words in a 256-row kernel. The receipt independently reverses each
move, requires the vacated location to be empty and verifies the
original kernel digest. The other images, including all outer programs
and packed model weights, retain their default hashes. **Pair the
program and the hardware.** Both crossed combinations and a missing
send at row 44 triggered the expected UVM TRANSPORT fatal. This is
runtime detection by the schedule monitor, not a loader version check.

On rgsver/node02, VCS X-2025.06-SP1 and UVM 1.2 with the ASAP7 SRAM
model passed 1,024 standalone dot products, 768 issued and 768
committed transfers. The three native five-layer Stories260K cases
had 374,592 exact fixed-point values in aggregate. All three trace
files matched the [default schedule](native_schedule_layer.json)
byte for byte. Both native faults fired. Verilator -Wall, the slang
front end and seven program tests passed. The first archive lacked
the post-run audit dependency. The corrected archive reproduced the
source trees byte for byte and the independent audit completed on the
same simulator logs.

| Measured busy cycles | Default | Two stages | Change |
|---|---:|---:|---:|
| Full, seeds 9710 and 9712, each | 83,750 | 83,771 | +21 |
| Split, seed 9711 | 145,536 | 145,556 | +20 |

The second stage is opt-in. Neither the default DC/Formality evidence
nor the LPU 1 placement and routing results apply to this change.
No clock improvement is claimed. The two-cycle KV trial was not
combined in this column. See the [joint replay](#joint-vxm-and-kv-pipeline-replay) below.

Use an external fresh directory. Set `base_linear` to the default
ASAP7 `linear_vliw` suite directory containing `linear.hex` and `simv`.
Runs used CPUs 38–39, one worker and single-threaded nested libraries.

```bash
profile="$REPO/synth/dc_fm_openroad/vxm_pipe"
model="$ASAP7_PDK/verilog/fakeram7_2048x39.v"
python3 -B "$profile/prepare.py" "$run/vxm_src"
cd "$run/vxm_src"
verilator --lint-only -Wall -j 1 --top-module groq_native_cluster \
    -f uvm_tb/vcs/native_layer/dut.f >lint.log 2>&1
yosys -m slang -p "read_slang --single-unit -j 1 --top groq_native_cluster --ast-compilation-only $(xargs <uvm_tb/vcs/native_layer/dut.f)" >slang.log 2>&1
for suite in linear_vliw native_layer; do
    python3 -B uvm_tb/vcs/run.py --out "$run/vxm_$suite" --jobs 1 \
        --asap7-sram "$model" "$suite"
done
python3 -B uvm_tb/vcs/native_layer/test_program.py
bash "$profile/mismatch.sh" "$base_linear" \
    "$run/vxm_linear_vliw/linear_vliw" "$run/cross"
python3 -B "$profile/audit.py" "$run/vxm_src" "$run/vxm_linear_vliw" \
    "$run/vxm_native_layer" "$run/cross" "$model"
```

## Joint VXM and KV pipeline replay

The [combined RTL replay](native_vxm_kv.json) uses both optional
profiles in the same VCS simulation. The outer 144-bit programs match
the two-cycle KV images exactly. The eight-slot matrix kernel matches
the two-stage VXM program. The generator checks the two source manifests
for overlap and verifies all 13 changed files against their respective
single-profile hashes.

| Busy cycles | Default | KV only | VXM only | Both |
|---|---:|---:|---:|---:|
| 9710 full | 83,750 | 84,390 | 83,771 | 84,411 |
| 9711 split 15 + 1 | 145,536 | 146,176 | 145,556 | 146,196 |
| 9712 alternate | 83,750 | 84,390 | 83,771 | 84,411 |

Each column independently matched the same three fixed-point reference
traces, **374,592 values per configuration**. The matrix issue and commit
counts, KV transactions and output IDs agree. Priming one KV read per
head adds 640 cycles at both VXM latencies. The sink deasserts ready every
fifth cycle. In 9711 the two-stage VXM shifted the response phase, with
63 stalls versus 64 for the one-stage VXM. The first comparison flagged
this difference. The audit now pairs the two runs with each VXM latency
when checking stalls and still checks the data traces across all four.

VCS X-2025.06-SP1 with UVM 1.2 on rgsver/node02 rejected the two native
faults and the same-bank GQA head substitution at PC 490. The eight
program tests, Verilator -Wall and Yosys/slang front-end checks passed.
The single-worker runs used CPUs 38–39. The joint profile is a functional
result. It has no new full-cluster DC, Formality or physical timing result.

```bash
profile="$REPO/synth/dc_fm_openroad/vxm_pipe"
model="$ASAP7_PDK/verilog/fakeram7_2048x39.v"
python3 -B "$profile/combined.py" "$run/joint_src"
cd "$run/joint_src"
verilator --lint-only -Wall -j 1 --top-module groq_native_cluster \
    -f uvm_tb/vcs/native_layer/dut.f >lint.log 2>&1
yosys -m slang -p "read_slang --single-unit -j 1 --top groq_native_cluster --ast-compilation-only $(xargs <uvm_tb/vcs/native_layer/dut.f)" >slang.log 2>&1
python3 -B uvm_tb/vcs/run.py --out "$run/joint" --jobs 1 \
    --asap7-sram "$model" native_layer
python3 -B uvm_tb/vcs/native_layer/test_program.py
python3 -B "$profile/../kv_pipe/check_head.py" "$run/joint/native_layer" "$run/joint/corrupt"
python3 -B "$profile/check_combined.py" "$run/joint_src" "$run/joint" "$model"
```
