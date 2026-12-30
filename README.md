# Groq LPU / TSP & NVIDIA Groq 3 LPX
**An independent tensor-streaming processor implementation in SystemVerilog.** Follow an operand from a compiler-assigned cycle through a matrix multiply to a vector consumer, then inspect the verification and physical timing evidence for that path.

[简体中文](README.zh-CN.md)　·　[Architecture guide](docs/ARCHITECTURE.md)　·　[Five figures (PDF)](docs/figures/architecture.pdf)　·　[Quick start](#quick-start)　·　[Five blocks](docs/NATIVE_Q12.md)　·　[Results](#verification-and-timing)　·　[MIT](LICENSE)

> [Engineering branch](https://github.com/docluka77/groq-lpu-lpx/tree/rgsver/uvm-regression) · Architecture checked at [`e814578`](https://github.com/docluka77/groq-lpu-lpx/commit/e8145786375322e40d6320ca93dbc0385de10b1a). Figure 3 records the earlier `e5565ee` global route.

[Text layout and evidence](docs/ARCHITECTURE.md#evidence-map) · [Repository images](docs/figures/README.md) · [PDF mirror](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/architecture.pdf)

[![Single-chip interfaces and the eight slices of one superlane, with sixteen registered streams in each direction](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/soc.png)](docs/ARCHITECTURE.md#one-chip)

*Figure 1. The optional AXI clock crossing is enabled here. Each superlane carries 16 streams in each direction. A read taps a 128-bit stream as it advances one position per clock.*

**Slice order**　`0 NIM ⇄ 1 MEM_W ⇄ 2 SXM ⇄ 3 VXM ⇄ 4 MXM_W ⇄ 5 ICU ⇄ 6 MXM_E ⇄ 7 MEM_E`

The project explores the functional slicing and static scheduling described in Groq’s [ISCA 2020 paper](https://groq.humain.ai/wp-content/uploads/2024/02/2020-Isca.pdf) and [ISCA 2022 paper](https://groq.humain.ai/wp-content/uploads/2023/05/GroqISCAPaper2022_ASoftwareDefinedTensorStreamingMultiprocessorForLargeScaleMachineLearning-1.pdf). [NVIDIA describes LPX](https://developer.nvidia.com/blog/inside-nvidia-groq-3-lpx-the-low-latency-inference-accelerator-for-the-nvidia-vera-rubin-platform/) at rack scale. **The 144-bit encoding, eight-position layout and RTL here are project designs.** No vendor binary compatibility or production silicon results are claimed.

## Follow one operand

With weights already loaded, a west SRAM read issued at cycle 0 reaches the west MXM at cycle 4. The multiply takes two cycles to inject a result. One westbound hop puts it at the vector unit in cycle 7. The compiler must reserve that stream at the right time.

[![A 144-bit slice word and a worked read at cycle 0, MAC at 4 and vector use at 7](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/schedule.png)](docs/ARCHITECTURE.md#scheduling)

*Figure 2. Worked schedule using the project latency table. Each slice has its own 144-bit word and PC. The diagram illustrates the timing rule, independent of any benchmark trace.*

| Trace the design | Start here | What to inspect |
|---|---|---|
| Program → instructions | [Model compiler](compiler/groq_model_compiler.py) · [Assembler](compiler/groq_assembler.py) · [GBIN](sw/groq_gbin.py) | Overlay allocation, instruction packing and checksums |
| Instructions → streams | [ISA](rtl/groq_pkg.sv) · [ICU](rtl/groq_icu_slice.sv) · [Fabric](rtl/groq_stream_fabric.sv) | Issue gating, stream direction, consumption and collision checks |
| Streams → arithmetic | [INT8 datapath](docs/ARCHITECTURE.md#matrix-slice) · [MXM RTL](rtl/groq_mxm_slice.sv) | Signed products, reduction and 32-bit wraparound |
| Chip → host | [Chip top](rtl/groq_lpu_chip_top.sv) · [CSR](rtl/groq_csr_ctrl.sv) · [DMA](rtl/groq_pcie_c2c_dma.sv) | APB control, reset, bank arbitration and telemetry |
| Cluster → readback | [Cluster diagram](docs/ARCHITECTURE.md#eight-chip-regression) · [Testbench](uvm_tb/vcs/prog_cluster/tb.sv) | Eight programmable cores, PCS links and the switch |

## Quick start

Use a fresh Linux checkout with Python 3 and NumPy. The **golden-model tests** run without a PDK or commercial simulator. Some tests regenerate files under `arch_model/vectors/`.

```bash
git clone --branch rgsver/uvm-regression https://github.com/docluka77/groq-lpu-lpx.git
cd groq-lpu-lpx
python3 -B -m unittest discover -s arch_model -p 'test_*.py' -v
```

<details>
<summary>Lint the complete chip with Verilator, with and without AXI clock crossing</summary>

Run from the checkout root in Bash. The file list comes from the same manifest as the chip testbench.

```bash
set -euo pipefail
mapfile -t rtl < <(grep -E '^(rtl|sram_ip)/.*\.sv$' uvm_tb/vcs/chip_commercial/sources.f)
for cdc in 0 1; do
  verilator --lint-only -Wall -Irtl -Isram_ip "-GP_ENABLE_AXIS_CDC=1'b$cdc" \
    --top-module groq_lpu_chip_top "${rtl[@]}"
done
```
</details>

<details>
<summary>Replay VCS/UVM, the service self-test and both cluster configurations</summary>

Use a configured VCS/UVM 1.2 environment with Verilator, NumPy, SentencePiece, PyTorch and the Stories260K assets. Set `GROQ_RUNS` to your output directory and `STORIES_MODEL` to the directory containing `stories260K.bin` and `tok512.model`. See [environment setup](docs/WSL_RECOVERY.md) and [the replay guide](docs/MXM_CTRL_RETIME.md#replay).

```bash
set -euo pipefail
: "${GROQ_RUNS:?set output root}" "${STORIES_MODEL:?set Stories260K directory}"
export GROQ_RUNS STORIES_MODEL
mkdir -p "$GROQ_RUNS"
run=$(mktemp -d "$GROQ_RUNS/readme.XXXXXXXX")
bash synth/dc_fm_openroad/run_step0.sh "$run/chip"
python3 -B uvm_tb/vcs/run.py --out "$run/default" --jobs 1 prog_cluster
python3 -B uvm_tb/vcs/run.py --out "$run/int8" --jobs 1 --mxm-int8-only prog_cluster
python3 -B synth/dc_fm_openroad/check_mxm_programs.py "$run/default/prog_cluster" "$run/int8/prog_cluster"
```
</details>

## Stories260K on the eight-LPU cluster

[Five full-width decoder blocks](docs/NATIVE_Q12.md) now run through the
[pipelined lockstep ICU](docs/NATIVE_Q12.md#fetch-and-issue), a pipelined Q12 VXM extension, 32-bit SXM and four
SECDED memory slices for KV. The previous layer interpreter is absent from
the native build. All 374,592 integer observations match the PyTorch oracle
and the archived traces. The full 16-token image now uses 18,977 issue rows and 97,187 host writes.
It takes 83,750 busy clocks, including 64 output stalls. The same input took
83,946 clocks at `31257a8`, 84,093 at `5f0cd8c` and
64,318 with the [earlier controller](docs/STORIES_FULL_VLIW.md).

| Scope | Recorded result | Evidence |
|---|---|---|
| Programmed INT8 tile | 1,024/1,024 signed dots, 768/768 commits. Removing a compiled NIM send triggered the expected fault | [144-bit slice program and VCS evidence](uvm_tb/vcs/linear_vliw/) |
| Five blocks, two texts | 124,864 integer values per run matched the independent PyTorch reference. Final residual cosines against FP32 were 0.999582 and 0.999491 | [Per-layer errors and commands](docs/STORIES_FULL_VLIW.md) |
| Retained history | Prefix of 15 tokens followed by one new token matched all 1,856 records from a single 16-token pass | [Native trace and image digests](docs/native_schedule_layer.json) |
| Native cluster structure | The original 105 logical CFG reads are now 8 synchronous stripes and 16 replicated LUTs. Both instruction stores use one bank per slot | [Current storage and historical counts](docs/NATIVE_Q12.md#storage-visible-after-rtl-lowering) |
| Pipelined cluster DC relink | All three tiers linked in class.db with 944 SRAM interfaces. Each check_design returned 1 with warnings. Fresh Formality checks cover IMEM and outer logic | [Tier boundaries and warnings](docs/NATIVE_BANKS.md#bounded-dc-relink) |
| Rebuilt native DC hierarchy | All eight LPU-to-PCS paths restored. The audit checked 2,304 active bits and 768 replay registers | [Netlist and withdrawn baseline](docs/NATIVE_BANKS.md#rebuilt-dc-interconnect) |
| Matrix shell LEC | Formality proved 46,333 points on the repaired interconnect and matrix shell. Eight LPU links and 32 SRAMs form its boundary | [Coverage and exclusions](docs/NATIVE_BANKS.md#matrix-shell-equivalence) |
| Registered-fetch cluster LEC | 93,426/93,426 outer points passed, including all 7,168 cut sources. Nine lower proofs rechecked against the preserved gates. SRAM internals excluded | [New boundaries and point inventory](docs/NATIVE_BANKS.md#registered-fetch-cluster-equivalence) |
| Previous outer cluster LEC | 93,933/93,933 passed, including the 1,024 matrix writeback sources and 6,144 arithmetic cuts. The LPU is proven separately | [Scope and replay](docs/NATIVE_BANKS.md#arithmetic-cutpoint-proof) |
| Hierarchical cluster LEC | LPU 51,183/51,183 with zero unmatched points and no arithmetic cuts. Ten proof boundaries cover the class.db logic with 944 SRAM instances as black boxes | [Composition and limits](docs/NATIVE_BANKS.md#hierarchical-logic-equivalence) |
| All four ASAP7 SRAM suites | 17 passes, 3 named faults caught, 374,592 exact fixed-point values | [Post-fetch VCS/UVM audit](docs/NATIVE_BANKS.md#asap7-sram-simulation-matrix-after-fetch-changes) |
| Frozen rgsver VCS replay | 48 suites, 137 passes and 23 expected failures. Two host timeouts recovered with identical vectors. 374,592 exact native values | [Logs and scope](docs/NATIVE_BANKS.md#frozen-server-regression) |
| Lockstep ICU and 512 SRAMs | DC preserved all banks. Formality passed 29,580 points, including 1,249 registers. The 944-macro assembly reuses 40 unchanged partitions | [Incremental evidence](docs/NATIVE_BANKS.md#lockstep-fetch-equivalence) |
| Native replay after the DMA change | At 579bc1b all 374,592 values matched. Formality passed 847/847 points at the native 10-bit DMA address width | [Tests and mutation](docs/NATIVE_BANKS.md#native-replay-after-the-dma-change) |
| Complete native ASAP7 gate map | 18 groups assembled into 192 definitions. The full hierarchy expands to 15,323,298 standard cells and 944 predictive SRAM macros | [Counts, audit and replay](docs/NATIVE_BANKS.md#complete-asap7-gate-map) |
| Full-depth IMEM floorplan | OpenROAD placed all 512 IMEM macros and checked 1,536 independent padding ties. Full-cluster import hit its 20 GiB cap | [Floorplan and import limits](docs/NATIVE_BANKS.md#hierarchical-storage-floorplans) |
| IMEM global route | 512 macros, 1,496 clock sinks, 0/0/0 overflow. At 2 ns, SS setup and hold are −4,623.54 and −2,272.33 ps. Timing is open | [TT/SS results and placement method](docs/NATIVE_BANKS.md#compact-imem-global-route) |
| Original monolithic IMEM gate replay | 262,144 slot payloads matched in VCS with unit delays. Default delays failed at row 2,048, slot 6. No SDF | [Cross-page diagnosis](docs/NATIVE_BANKS.md#imem-gate-replay) |
| Physical instruction slot | 64 macros at 2 ns. Both corners met setup and hold. Eight routed copies with the mapped ICU passed all 262,144 slot reads at VCS default delays | [Scope and checks](docs/NATIVE_BANKS.md#physical-instruction-slot) |
| IMEM cross-slot routing | M2 pin access and M8/M9 trunks cut slew violations from 2,661 to 542. SS setup/hold −4,664.74/−1,367.47 ps. Full-depth VCS passed. Both corners remain open | [Dual-corner route](docs/NATIVE_BANKS.md#imem-routing-over-slot-interiors) |
| Pipelined IMEM after register clock ECO | Default VCS passed all 262,144 reads, 15 delays and 128 stalls. Both corners still fail 2 ns | [One-pin change and timing](docs/NATIVE_BANKS.md#imem-register-clock-branch) |
| Pipelined IMEM before clock ECO | Eight slot views, 512 SRAMs. Timing fails at both corners. Default-delay VCS fails on row 2,047. Only the unit-delay diagnostic passes 262,144 slot reads | [Trace and timing](docs/NATIVE_BANKS.md#pipelined-imem-after-global-routing) |
| Original routed IMEM with ICU | Eight slots and parent gates passed 262,144 reads at default VCS delays. Zero global-route overflow, both corners miss 2 ns | [Timing and failing baseline](docs/NATIVE_BANKS.md#routed-imem-with-icu) |
| Two-cycle KV at 2 ns | Grouped clocks pass TT/SS setup and hold, zero slew, cap and overflow. SS setup margin 10.94 ps | [Gate replay and timing](docs/NATIVE_BANKS.md#kv-clock-groups-at-2-ns) |
| Earlier memory abstracts at 2.25 ns | Standalone LPU MEM and two-cycle KV meet TT/SS setup and hold here. Both miss SS setup at 2.00 ns | [Clock sweep, LEF and Liberty](docs/NATIVE_BANKS.md#memory-abstracts-at-225-ns) |
| Two-cycle KV after clock repair | All 648 clock sinks traced. TT setup +408.73 ps, SS setup −148.75 ps. Hold, slew, cap and overflow pass | [Global routing](docs/NATIVE_BANKS.md#kv-clock-coverage-and-route) |
| Optional two-cycle KV | Score lookahead, 374,592 exact values and 640 extra cycles. KV-only DC/Formality passed 9,138 points | [Schedule and scope](docs/NATIVE_BANKS.md#pipelined-kv-reads-and-score-lookahead) |
| Specialized KV map | 64 SRAMs, 8 SECDED blocks and 7,236 standard cells. VCS checked 786,432 bits and detected a flipped write before placement | [Mapping and replay](docs/NATIVE_BANKS.md#kv-control-specialization) |
| Earlier routed KV gates | Repaired 512 disconnected inputs. All 786,432 payload bits matched in VCS. 64 SRAMs, zero routing overflow, 608 register endpoints still unconstrained | [Import issue and dual-corner results](docs/NATIVE_BANKS.md#kv-global-route-and-gate-replay) |
| Complete native parent floorplan | 69 fixed blocks, 2,335,299 parent cells including ties, 508 top ports. No open block signal pins or macro overlaps. Parent routing and STA are open | [OpenDB inventory](docs/NATIVE_BANKS.md#native-cluster-parent-floorplan) |
| Routed MXM functional replay | All 212,160 bits matched in VCS, injected activation error detected at cycle 18. No SDF | [Gate replay](docs/NATIVE_BANKS.md#routed-mxm-functional-replay) |
| Combined VXM and KV pipelines | 374,592 exact values with both profiles enabled. 84,411 full busy cycles, 146,196 split. Wrong GQA head rejected at PC 490 | [Four-configuration comparison](docs/NATIVE_BANKS.md#joint-vxm-and-kv-pipeline-replay) |
| Optional two-stage VXM in the inner LPUs | 144 kernel words rescheduled. All 374,592 values match. Both crossed programs rejected. Full run costs 21 extra busy cycles | [RTL, compiler and replay](docs/NATIVE_BANKS.md#optional-two-stage-vxm-schedule-for-the-inner-icus) |
| Hierarchical LPU 1 global route | 597,257 nets, zero overflow, 442 constant endpoints verified. SS setup −5,047.84 ps and hold −1,828.09 ps, 6,124 slew and 2 cap violations | [Paths and clock checks](docs/NATIVE_BANKS.md#hierarchical-lpu-1-global-routing) |
| Hierarchical LPU 1 through CTS | Placement checks passed. Reopened CTS database reproduced pre-route WNS and TNS. Setup and hold remain negative | [Checkpoints and limits](docs/NATIVE_BANKS.md#hierarchical-lpu-placement-and-clock-tree) |
| Chips 1–7 with dual-corner MXM and MEM views | Seven distinct databases, 32,606 connected internal block pins. Chip 0 retains its own logic | [Seven imports](docs/NATIVE_BANKS.md#seven-independent-four-block-imports) |
| Chip 1 with four physical blocks | Both MXM and MEM views reload at TT and SS. All 4,658 internal signal terminals connect and 3,419 parent pins are unchanged | [LPU block audit](docs/NATIVE_BANKS.md#native-lpu-with-two-mxms-and-two-memories) |
| Native MXM routing control | 461,044 nets, no overflow. At 2 ns, SS setup −2,885.17 ps and hold −468.10 ps. 561 slew violations | [Unrepaired checkpoint](docs/NATIVE_BANKS.md#native-mxm-post-cts-routing-control) |
| Native physical interfaces | All 86,494 signal terminals match across 69 instances. Eight separate LPU databases have identical pin geometry | [Per-bit audit](docs/NATIVE_BANKS.md#physical-interfaces-for-the-native-cluster) |
| Eight LPU floorplans | 8/8 separate imports, 16 fixed LPU MEM blocks, 10,503,723 logic cells before tie insertion. No cell placement or routing claim | [Physical databases and audit](docs/NATIVE_BANKS.md#eight-lpu-floorplans) |
| Eight LPU boundaries | Each interface drops from 69,555 to 3,419 bits with all parent reads preserved. All five wiring mutations rejected. Full VCS gate link passed | [Structural check](docs/NATIVE_BANKS.md#native-lpu-boundary-specialization) |
| Native MXM gate check | 445,256 mapped cells per slice. VCS matched 212,160 output bits against RTL. Seven input symmetries checked across all 16 sites by structure and cell models | [Sharing and scope](docs/NATIVE_BANKS.md#native-mxm-implementation-boundary) |
| Native 16 × 512-bit register file | One definition used 50 times in the map. At 2 ns, standalone SS setup/hold +60.42/+34.92 ps, TT +440.29/+65.28 ps. Zero slew, cap and GRT overflow. Masked gate replay passed | [Row block](docs/NATIVE_BANKS.md#row-register-file-buffer-repair) |
| Cluster after LPU MEM and row file repair | VCS linked all 16 updated memory and 50 row instances in the full gate cluster. Routed subtrees cover 2,975,992 of 15,767,055 standard cells and all 944 SRAMs. Inter-block routing is open | [Hierarchy and limits](docs/NATIVE_BANKS.md#routed-leaf-coverage-after-rebinding) · [458 output diagnostics](docs/NATIVE_BANKS.md#gate-output-direction-audit) |
| Earlier cluster with routed memory subtrees | 944 SRAMs, 15,484,889 standard cells. VCS built the complete gate executable. No model stimulus or SDF applied. Logic outside the subtrees is still pre-placement | [Bindings and scope](docs/NATIVE_BANKS.md#routed-storage-in-the-cluster-netlist) |
| Native cluster with pipelined fetch | 15,331,442 mapped cells, 944 SRAMs and all eight inner ICUs. Full-cluster routing remains open | [Recursive count and input checks](docs/NATIVE_BANKS.md#updated-asap7-hierarchy) |
| Earlier cluster import | OpenDB checked 13 isolated probes. The 944-SRAM map now includes 5,192 input and 5,143 output adapters after VCS caught floating syndrome bits | [Checks and limits](docs/NATIVE_BANKS.md#output-aliases-at-sram-boundaries) |
| LPU MEM at 2 ns after output pin placement | TT setup/hold +459.71/+55.68 ps, SS +3.77/+16.03 ps. No slew, cap or global routing overflow. 524,288 bits and 144 SECDED cases passed | [Standalone route](docs/NATIVE_BANKS.md#lpu-mem-east-side-read-ports) |
| Earlier LPU MEM clock groups at 2 ns | SS setup improved from −216.22 to −96.44 ps. 33 nonpositive paths remain. Both holds pass and slew, capacitance and GRT overflow counts are zero | [Clock branches and VCS checks](docs/NATIVE_BANKS.md#lpu-mem-clock-groups) |
| Earlier single-cycle KV and LPU MEM at 2 ns | Both partitions pass TT setup and both corners for hold, slew and capacitance. SS setup misses by 676.54 ps for KV and 216.22 ps for LPU MEM. Both passed default-delay VCS gate replay | [Wrapper and hold repair](docs/NATIVE_BANKS.md#memory-hold-repair) |
| LPU MEM with balanced ECC | 16 macros at 2 ns. TT setup +67.15 ps, hold +66.98 ps. SS setup −591.23 ps, hold +66.83 ps. Seven slew violations remain. Gate replay passed | [Route and coverage](docs/NATIVE_BANKS.md#balanced-lpu-memory) |
| Earlier matrix SRAM partitions | 3 designs account for 288 macro instances. The buffered instruction bank meets TT/SS checks. Both MEM routes pass ECC replay but miss timing | [Isolated P&R and gate replay](docs/NATIVE_BANKS.md#matrix-sram-partitions) |
| Paired CFG global route | 80 macros at 2 ns. SS setup +100.90 ps, hold +186.67 ps. Both corners met with zero slew, capacitance or overflow violations. VCS gate replay passed | [Measured results](docs/NATIVE_BANKS.md#paired-cfg-route) |
| Full native storage inventory | 944 SRAM instances before mapping. 218 logical arrays remain. The first full map exhausted its memory cap | [Exact instance paths, warnings and limits](docs/NATIVE_BANKS.md#full-pre-map-inventory) |
| Banked parameter block | 80 SRAMs retained in DC. Formality matched 5,784 points. Address sweeps passed with the IHP and ASAP7 models | [Bank layout and scope](docs/NATIVE_BANKS.md) |
| Banked regression | 18 simulator invocations. Both four-suite matrices passed 8 positive and 5 named fault cases using shared compatibility tests | [Case matrix and hashes](docs/NATIVE_Q12.md#banked-replay-and-compatibility-tests) |
| IHP SG13G2 functional replay | 616 data + 160 ECC macro models in each test. Three traces matched all 374,592 fixed-point values, two fault cases detected | [Instance census and trace hashes](docs/NATIVE_BANKS.md#whole-layer-ihp-functional-replay) |
| Earlier flat parameter route | 80 predictive ASAP7 macros, 0/0/0 overflow at 2 ns. SS setup −795.75 ps, hold −1,223.97 ps. Timing remains open | [TT/SS diagnostic and model limits](docs/NATIVE_BANKS.md#parameter-block-physical-diagnostic) |
| Outer instruction memory | 8 synchronous 144-bit banks, 512 ASAP7 macro interfaces, 29,235 passing Formality compare points | [IMEM proof and unread signals](docs/NATIVE_BANKS.md#outer-program-memory) |
| Nine native-path blocks at `5f0cd8c` | DC and Formality agreed on 94,629 compare points in class.db. The full cluster passed DC source analysis | [Block breakdown and outstanding diagnostics](docs/NATIVE_Q12_LEC.md) |

## Verification and timing

[Integrated DOT and DMA](docs/DOT_DMA_INTEGRATION.md) retains two-cycle
DOT latency and II=1. The [48-suite replay](uvm_tb/vcs/snapshot_dot_dma.json)
has 137 passes and 23 intended failures. DC/Formality proved 269 DOT
points. A separate ABC check proved all 164 next-state and 105 output
bits against ASAP7. Global routing clears hold in both corners. The
two-net repair still misses setup by 1137.3966 ps TT and 2224.2964 ps
SS and has one slew violation. A subsequent one-net trial raises the
count to 25. The [routed path audit](docs/DOT_DMA_INTEGRATION.md#what-limits-the-routed-chip)
identifies the worst DOT paths and counts endpoints launched by DMA
overlap and IMEM row-hit registers. Historical FP32 checks remain open.

[DOT and FIFO path measurements](docs/CHIP_DOT_DMA_PROBES.md) on the
archived B map isolate the two SRAM grants and the parity error path.
The FIFO census checks the hold and write function of every storage bit.

[Twelve bank-address control taps](docs/CHIP_BANK_ADDRESS_TIMING.md)
bring the default-engine chip to 6,617 TT and 33,920 SS failing setup
endpoints, down from 11,161 and 33,938 on F. The carry-save variant
has better worst slack but more failing endpoints. Both miss 1200 ps
before placement on predictive ASAP7.

[DOT with two FIFO load changes](docs/DOT_CSA_MEMORY.md) clears 1,000
TT failures on the trial map. A further IMEM tap clears 5,877 TT failures
from one fixed launch and zero globally. The two corners still fail setup.

[One IMEM decode tap](docs/IMEM_GRANT_TIMING.md) on the frozen F map
removed 1,353 TT and 18 SS setup failures without adding new ones.
At each corner 18 endpoints lost some margin. The reduced chip still
fails 1200 ps before placement. This map uses the default DOT engine.

The [16-lane DOT carry-save trial](docs/DOT_CSA_TIMING.md) passed 269/269
direct engine RTL-to-DC points. The reduced-chip 1200 ps pre-placement
setup WNS was −777.6227 ps TT and −1715.8754 ps SS. The trial remains
optional because aggregate slack and endpoint counts trail the earlier
FIFO map. The five-suite regression covers this trial only.

[Full VCS replay of `4ab2e8c`](docs/REGRESSION_4AB2E8C.md) completed
**48 suites, 160 cases** on one RTL revision. All 137 positives passed
and all 23 injections failed as expected. The [case snapshot](uvm_tb/vcs/snapshot_4ab2e8c.json)
records every verdict. The separate native-layer zero-warning and exact
historical FP32 checks remain open. The three paired integer traces agree.

[Mode 5 scale correction](docs/DOT_E4M3.md) fixed E4M3 subnormal
exponents in the DOT engine and both DPI models. A port-level VCS sweep
went from 22,428 failing vectors to zero in 262,144. Five bounded SAT
checks, both CDC lint configurations, seven chip cases and both 6/6
program-cluster runs passed. The engine still uses one scale pair per
32 terms. Earlier timing and cumulative regression results below apply
to their original RTL snapshots.

[FIFO read-pointer timing](docs/CHIP_FIFO_TIMING.md) removed 661 TT
setup failures on top of the nine DOT pin changes. The core negative
endpoint sum shrank in magnitude by 40.47% TT and 8.31% SS. Setup at
1200 ps still fails at 11,161/33,938 endpoints, with pre-placement WNS
of −943.3392/−2025.0275 ps. A separate DOT trial improved worst slack
slightly but worsened aggregate SS slack.

[Critical DOT loads](docs/CHIP_DOT_LOADS.md) improved 1200 ps pre-placement
setup WNS by 20.0082 ps TT and 41.2752 ps SS on a fresh `4ab2e8c` map.
The nine-pin candidate still fails at −943.3392/−2025.0275 ps. Hold and
electrical checks pass. All 11,822/33,938 failing endpoints remain.

[Local DMA write grants](docs/DMA_LOCAL_GRANTS.md) bring pre-placement
1200 ps core setup WNS to −963.3474 ps TT and −2066.3027 ps SS.
The aggregate negative slack improves at both corners, with 677 fewer
failing TT endpoints and eight fewer at SS. Paths from the FIFO read
pointer regress. Full-chip setup remains open.

[KV and AXI experiments](docs/INGRESS_TRIALS.md) remain separate patches.
Storing parity gained 96.5320 / 145.6347 ps on the fixed FIFO launch
but lost 10.5683 / 12.0476 ps of chip setup margin at TT/SS.

[Before the DMA change](docs/DOT_SCALE_TIMING.md) the corrected chip had
−986.5133 ps TT and −2114.5181 ps SS setup WNS. Hold stays positive.
The 584,360-point Formality comparison covers inserted buffer trees.
Timing uses predictive ASAP7 before placement with ideal clocks and
zero wire RC.

[Standalone 16-lane DOT gate replay](docs/DOT_GATE.md) matched all
105 bits for 8,192 sampled edges and passed the 262,144-vector
mode 5 oracle. The direct Formality comparison timed out during
verification after matching all 269 points. Equivalence remains open.

[Delayed FP4 block masking](docs/DOT_MASK_TRIAL.md) improved the worst
pre-placement setup path by 332.8950 ps TT and 580.8194 ps SS. Both
corners gained failing endpoints and lost aggregate slack. The two
replay patches stay outside production RTL.

[Direct DOT equivalence](docs/DOT_GATE.md#rebalanced-direct-proof)
passed **269/269** points with DC Ultra and native SVF on the example
library, including all 31 previously unresolved sum bits. Prioritizing only
the 64 sign subtractors while keeping all register bits cut the reported
depth from 138 to 58 levels at higher cell area. The original
netlist remains inconclusive. The ASAP7 DOT and full-chip proofs remain open.

[Decode schedule replay](docs/DECODE_REPLAY.md) accounts for 2,842,176
transfers across eight chips. All 904 predictions agree with the paired
rolling runs. Tail preload preserved all 456 predictions across four
short cases after aligning by slot lifetime. A separate 16 × 512 run
matched all 8,192 reference predictions. The [full network decode](docs/DECODE_REPLAY.md#full-length-network-decode)
matched 284 resident predictions in order, including 256 generated tokens.
The cumulative pre-correction snapshot covers 44/44 suites at
`b7ebf96` with 129 passes and 18 expected failures. The branch has
since grown to 48 suites. The historical total excludes newer RTL.
For the paired 16-user workload, the barrier and dense rolling schedules
delivered 445.185 and 735.730 feedback tokens per million simulated
cycles in the retirement window.

[Stories260K prompt and feedback checks](docs/TURBO_POOL_INPUTS.md)
bring production RTL coverage to 38/44 VCS suites with 114 passes
and 18 expected failures. The three 64-slot cases retired 2,336 requests.
With 64 active users, seed 9262 measured 500,858 cycles to the first
token at p50 and 1,914.57 feedback tokens per million cycles in the
common decode interval. The corrected counter excludes predictions
that precede the end of prefill for the last user. These are decode-pool
simulation results.

[DOT preselection trial and APB regression](docs/DOT_PRESELECT.md)
adds chip seed 9507. That earlier RTL snapshot covered 37/44 VCS
suites with 111 passes and 18 expected failures. The experimental patch
lost 87.8634 ps TT and 85.7444 ps SS of chip setup margin before placement.
A second trial improved standalone DOT timing but lost 171.3030 ps of
SS margin in the chip. A third trial moved sign handling before left
alignment, gaining 207.7719 ps TT and 376.2986 ps SS. It added 8 and
33 violating endpoints respectively, and both total negative slacks
worsened. The MEM design remains the baseline. These trials use SAT and
Formality cuts. Direct uncut RTL comparison timed out.

[LPX verification](docs/LPX_DPI_RECOVERY.md) adds a VCS manifest for
DOT, PCS and DMA. The positive run passed 10,800 comparisons and the
negative run caught all three injected faults. The updated DPI passed
655,360 arithmetic checks. Including the turbo replay, that snapshot
had 30/44 suites recorded, with 87 passes and 18 expected failures.

[MEM address preselection and clock-group coverage](docs/MEM_ADDRESS_PRESELECT.md)
improve SS ICU and MBIST slack by 26.1583 and 70.1517 ps. At 1200 ps
the reduced pre-placement chip still fails setup at −955.0883 ps TT
and −2048.9241 ps SS. Both worst paths reach the low-precision DOT
engine. TT WNS lost 0.8869 ps. The direct reduced LPU comparison passed
100,681 points. The new RTL snapshot covers 28/43 VCS suites with 84
passes and 17 expected failures. Older coverage and routing results
below apply to their recorded RTL revisions.

[Wide Split-KV rescaling](docs/SPLIT_KV_WIDE.md) uses existing 144-bit
instructions. On the fixed 32K fixture the observed cosine against FP64
rose from 0.584197 to 0.792598 and execution fell from 34,898 to 34,094
cycles. Both programs still use a host relay. The default schedule
remains available with unchanged binaries.

[Layer 0 and decode evidence](docs/LAYER0_READBACK.md) adds 10 real-weight
projection programs and five Stories260K decode suites. Across launcher and
compiler revisions on unchanged chip RTL, 31 of 43 manifest suites
recorded 94 passes, 17 expected failures and zero unexpected failures.
Each manifest case counts once. The host still reduces and rescales
the Qwen projections.

[The eight-row write decoder trial](docs/SRAM_WRITE_DECODE.md) passed
state, four-state and block gate checks. It lost 37.0825 ps on SS ICU
and 35.1974 ps on SS MBIST at chip level. The production SRAM remains
unchanged. The trial patch and validation scripts are available for replay.

[Regression repairs](docs/REGRESSION_REPAIRS.md) cover 24 of 43 VCS suites
with 72 passes, 16 expected failures and no unexpected failures. Four
short Split-KV programs now stop at the loaded boundary. A 32K replay
uses actual RTL carry words through a host relay. The separate Qwen2.5
sampler replay matched 384 fields from 64 archived steps.

[Chip timing after NIM preselection](docs/NIM_PRESELECT.md#chip-timing-after-nim-preselection)
improves the SS ICU path by 93.8465 ps to −740.9033 ps. SS product
setup still fails on 6,157 of 8,192 inputs before placement.

[NIM preselection](docs/NIM_PRESELECT.md) moves stream and route
selection ahead of issue. Direct LPU RTL equivalence passed 100,681
points in the pipelined INT8 configuration. The NIM block passed
1,209 points in each gate flow. On the [preceding KV chip map](docs/KV_CHIP_TIMING.md)
all eight handshake output checks pass with explicit buffers. Its
SS ICU and reduction paths still miss setup by 834.75 and 782.42 ps.

[KV ingress](docs/KV_INGRESS.md) adds **kv_in_ready_o** and
**kv_pending_o**. Hold the input until accepted and wait for drain before
reusing SRAM. Both KV and DMA tests passed on 1, 2 and 4 superlanes with
inferred and external RAM. The [preceding MEM chip map](docs/MEM_CHIP_TIMING.md)
has +28.58 ps TT and −569.65 ps SS product setup slack before placement.
The effective ICU enable still misses by 847.50 ps at SS.

[Concurrent MEM writes](docs/MEM_HOST_WRITES.md) now preserve host and
VLIW full words in distinct banks. The same test that caught 10 wrong
reads and 2 missed collisions passes with inferred and external RAM.
Both storage configurations passed 18 targeted VCS/UVM cases each.
The [remapped ICU baseline](docs/ICU_ROW_TIMING.md#remap-after-tying-off-disabled-outputs)
still misses SS enable setup by 1,197.91 ps before placement.

[Registered fetch and buffer timing](docs/ICU_ROW_TIMING.md) on the
1,200 ps reduced ASAP7 chip improves SS telemetry setup from −752.51 to
−228.91 ps. Product setup failures fell from 2,701 to 0 at TT and from
7,824 to 6,450 at SS. The new row inputs still have 39 SS failures.
Through the ICU enable, SS regressed to −1,190.69 ps. These are directed
checks before placement on the enabled snapshot `d9d2b81`.

[Registered eight-row instruction fetch](docs/ICU_REGISTERED_ROW.md) keeps the
144-bit issue schedule. The enabled chip passed 6/6 VCS seeds, both cluster
modes passed 6/6 each and both mapped ICU and IMEM passed block checks.
Driving the unused row output to zero resolved 64 unmatched points.
Both ICU modes passed DC and ASAP7 block comparisons with zero unmatched
points. The chip map is tied to the earlier enabled-source snapshot.

[Full-chip fanout experiments](docs/CHIP_FANOUT.md) on one fixed ASAP7 FF map bring bank-to-product setup to +420.65 ps TT and +24.03 ps SS across all 8,192 destinations. With unrestricted launches, 2,701 TT and 7,824 SS product endpoints still fail. The 230,991-point Formality check covers the new buffer connections. These results precede placement and wire RC.

Across four unplaced maps the [MXM weight-bank selector](docs/MXM_CTRL_RETIME.md#weight-bank-select-loads-before-placement) drives 2,184 and 2,181 pins on its two polarities in each MXM. The east selector launches the worst directed product-input path in both corners.

[ASAP7 SRAM masks](docs/ASAP7_SRAM_MASKS.md) now pass all 512 byte masks on each of the primary and spare rows. The two-macro chip binding uses whole words. Both inferred and external-model builds passed 18 targeted VCS cases each. The recovered RAM libraries only provide TT timing.

[Full-chip March comparison](docs/SRAM_MARCH_RETENTION.md#full-chip-comparison-before-placement) at `c0a1398` reduced the mapped count to 768,238 standard cells. Before placement, SS MBIST setup slack gained 3,470.1 ps to −6,126.8 ps. The product input was unchanged and the reduction lost 10.4 ps. Both corners still fail.

[March retention fix](docs/SRAM_MARCH_RETENTION.md) prevents missed errors and false failures when sleep interrupts a read and compare. The 8×72 inferred block passed four SAT checks and two independent gate comparisons (810 DC and 814 ASAP7 points). Both observed maps fail SS setup. [Repeated mapping](docs/SRAM_MARCH_RETENTION.md#mapping-repeatability) produced different deltas on identical sources.

[Full-chip IMEM results](docs/IMEM_PREDECODE.md#full-chip-comparison-before-placement) at `164467d` show 11,873 fewer mapped cells. Before placement, worst MXM PC to APB setup slack at SS improved from −10,765.5 to −1,253.2 ps. PC101 lost 237.1 ps and became the limiting bit. All seven directed checks still fail in both corners.

[Eight-row IMEM predecode](docs/IMEM_PREDECODE.md) reduced the mapped block area by 10.50%. The standalone SS fetch probe has +21.85 ps of setup slack. RTL equivalence, DC with native SVF and ASAP7 cross-tool LEC each passed 10,376 points.

In a [full-chip comparison before placement](docs/MXM_ZERO_TELEMETRY.md#full-chip-comparison-before-placement), PC101 to APB setup slack at SS improved from −3,103.1 to −1,016.2 ps. The mapped cell count grew 0.84%. The wider PC search still fails and MBIST regressed 125.1 ps at TT. The candidate awaits physical routing.

[INT8 telemetry](docs/MXM_ZERO_TELEMETRY.md) now counts each candidate stream before selecting the five-bit result. The original and revised RTL both returned 7 active and 32 idle on the directed APB test. Direct DC and ASAP7 equivalence passed for the new selector. The routed figures below still refer to the earlier design.

[WSL replay of the e5565ee baseline](docs/WSL_RECOVERY.md) passed strict lint, all 18 targeted VCS cases, the service self-test, CSR and ICU properties, MXM reference checks and five hierarchical DC comparisons. See the [source-by-source architecture comparison](docs/GROQ_PPA_AND_GAP_ANALYSIS.md#4-architecture-gaps-by-generation).

Recorded evidence through [`e5565ee`](https://github.com/docluka77/groq-lpu-lpx/commit/e5565ee5e1851ae487cbaf5dc396ef1a470c6253). The top-level route, the eight-chip testbench and the equivalence runs cover different hardware scopes.

| Scope | Recorded result | Evidence |
|---|---|---|
| Single-chip integration | 6/6 VCS/UVM cases, including concurrent RUN and MBIST on 1, 2 and 4 superlanes | [Functional checks](docs/MXM_CTRL_RETIME.md) |
| Programmable cluster | 6/6 cases in each build. Seed 9106 used cropped Stories260K weights and synthetic KV history. **569 cycles**, three readbacks. This case does not establish model accuracy | [Programs and workload](docs/MXM_CTRL_RETIME.md) |
| Retimed INT8 MXM | 12,288 sampled edges comparing the old RTL, new RTL and a scalar model | [Test harness](synth/dc_fm_openroad/run_mxm_retime.sh) |
| Block equivalence | Five DC comparisons, 14,228 points. Five ASAP7 comparisons, 13,956 points, including SAT-checked normalized references | [LEC scope and limits](docs/MXM_CTRL_RETIME.md#cross-tool-equivalence-on-predictive-asap7) |

[A separate carry-selection experiment](docs/MXM_CTRL_RETIME.md#west-column-carry-selection-experiment) improves standalone SS column slack by 75.99 ps. It still misses 1,200 ps and remains outside the chip RTL.

[Later pre-placement STA](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/MEM_ADDRESS_PRESELECT.md) on the reduced `a5fd3c1` chip used ideal clocks and FF storage. Core setup was −955.0883 ps TT and −2048.9241 ps SS, from `csr_dot_mode[2]` to the low-precision DOT tree. The older global route below includes estimated wire delay. The two stages cannot measure a speedup.

### Historical global route · e5565ee

One superlane, four banks per memory slice, three address bits and eight IMEM entries per slice. Both INT8 MXMs, the pipelined VXM and sampler, LPX engines and AXI clock crossing are enabled. The **1,200 ps core target still fails setup**. Hold, maximum slew and maximum capacitance pass in both reported corners.

| ASAP7 corner | Core setup | Core hold | Host setup | Host hold |
|---|---:|---:|---:|---:|
| TT · 0.70 V · 25 °C | −2,306.94 ps | +24.61 ps | +1,465.54 ps | +43.95 ps |
| SS · 0.63 V · 100 °C | −3,702.11 ps | +32.08 ps | +1,076.30 ps | +63.61 ps |

[![Core critical path and paired TT and SS setup slack, with the worst SS value of minus 3.702 nanoseconds](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/timing.png)](docs/ARCHITECTURE.md#timing)

*Figure 3. The earlier path crossed PC range checking and east MXM operand selection before counting zeros for the APB read. Later INT8 RTL computes per-stream counts before selecting one.*

[OpenROAD run](docs/CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout) · [Measured JSON](synth/dc_fm_openroad/ppa_measured.json) · [Readiness audit](docs/COMMERCIAL_READINESS_AUDIT.md)

These values use estimated parasitics after M2–M9 global routing on the **predictive ASAP7 PDK**. Zero global overflow does not establish detailed-route DRC, extracted timing or foundry signoff. Full-chip RTL-to-gate equivalence remains open.

## Explore further

- **Hardware** · [SRAM and ECC](sram_ip/README.md) · [Sampler pipeline](docs/SAMPLER_PIPELINE.md) · [Network and replay](docs/pcs_and_switch_review.md)
- **Workloads** · [Operator tests](docs/LLM_OPERATOR_BENCHMARKS.md) · [Long-context and Qwen experiments](docs/COMMERCIAL_32K_7B_CHIP_EVAL.md). These earlier reports mix RTL cases and GPU evaluation. The 569-cycle case does not measure full-model token throughput.
- **Engineering records** · [Documentation index](docs/README.md) · [Architectural gaps](docs/GROQ_ARCH_GAP_AUDIT.md) · [Prior module catalog and regression matrices](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/README.md)

This is an independent project with no affiliation to Groq or NVIDIA. The [MIT license](LICENSE) applies to project code. External models, PDKs, tools and cited publications retain their own terms.
