# Experimental record

[English guide](README.md) · [中文图解](README.zh-CN.md) · [Cycle ledger](trace.md) · [Pinned source](https://github.com/docluka77/groq-lpu-lpx/tree/8566f0448f83d63ff3b850439c67c897e73e0e3b)

## Simulation

The experiment used WSL 2 Ubuntu 24.04, one logical CPU and one worker. The simulator was Synopsys VCS X-2025.06-SP1 with UVM 1.2. The [fixture](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/uvm_tb/vcs/prog_cluster/tb.sv) used eight chips, 1,024 IMEM entries per slice, accumulator snapshots, INT8 product registers, the single-stage VXM and no local fill. A passive observer sampled the execution counter before state updates. Inputs came from [prepare.py](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/uvm_tb/vcs/prog_cluster/prepare.py). All five sets of IMEM, SRAM and expected-readback images were byte-identical to their archived counterparts.

| Seed | Workload | IMEM words | Cycles | Readback words | CRC recoveries | Valid issues C0 / C1 | MXM executions W / E on C0 |
|---:|---|---:|---:|---:|---:|---:|---:|
| 9101 | dual II 2 | 9,432 | 366 | 960 | 0 | 1239 / 1239 | 20 / 20 |
| 9102 | dual II 2 with faults | 9,432 | 366 | 960 | 64 | 1239 / 1239 | 20 / 20 |
| 9103 | dual II 1 | 6,592 | 273 | 960 | 0 | 884 / 884 | 20 / 20 |
| 9104 | single II 2 | 9,768 | 306 | 960 | 0 | 1251 / 1251 | 40 / 0 |
| 9105 | FFN SwiGLU loop | 946 | 220 | 4 | 0 | 322 / 204 | 4 / 4 |
| 9106 | reduced layer | 1,160 | 569 | 3 | 0 | 647 / 152 | 3 / 2 |

The six runs have zero UVM errors and fatals. All 3,847 readback events matched cycle, chip and data. The first four runs reuse the same 1,280 reference outputs. Each run transfers 5,120 signed partials in 960 words of 16 bytes each. The final two runs check a reduced FFN and a cropped transformer fixture with synthetic history. They do not establish full-model execution.

| Check | Scope | Result |
|---|---|---|
| PC and 144-bit word vs loaded IMEM | All valid samples on chips 0 and 1 across six runs | 10,551 matches |
| Signed matrix reference | Chip 0, both engines, both banks, clear, preload and output state | 173 matrix executions, 2,768 output lanes |
| Captured products vs signed byte multiplication | Chip 0, MXM W, column 0 | 107 × 16 products and 107 deltas matched |
| Byte selection vs 512-bit snapshot | Chip 0, first four runs | 480 planes × 16 lanes matched |
| VXM arithmetic on seeds 9105–9106 | ADD, SUB, MUL, SWIGLU, SUM, MAX and RNE operations on chip 0 | 58 instructions × 16 lanes matched both observed outputs |
| CRC16 over raw payload and metadata | All original sends by chip 0 | 501 matches |
| Host reconstruction vs PyTorch int64 | Three linear products, four runs | 5,120 equal integers across repeated inputs |

For the first four runs, every source transfer at registered TX cycle t matched the destination readback at t+14. The observer checked release at t+3 and sink at t+11. The [stock checker](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/uvm_tb/vcs/prog_cluster/check.py) separately reported `PROG_CLUSTER_OK 4`. The archived [48-suite regression](../atlas/suites.csv) is a different set of runs.

### Reproduce the program checks

From the [pinned revision](https://github.com/docluka77/groq-lpu-lpx/tree/8566f0448f83d63ff3b850439c67c897e73e0e3b) with a configured VCS environment, project Python dependencies and `STORIES_MODEL` pointing to the prepared assets, the [repository runner](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/uvm_tb/vcs/run.py) accepts the following command. Choose an output directory that does not exist.

```bash
python3 -B uvm_tb/vcs/run.py prog_cluster --mxm-int8-only --jobs 1 --out run-stream-check
```

The command exercises the stock suite. For this study a separate harness used the same [file list](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/uvm_tb/vcs/prog_cluster/sources.f), [six test arguments](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/uvm_tb/vcs/prog_cluster/tests.tsv) and `GROQ_TEST_INT8_PRODUCT_REG` define. To inspect the same signals, sample `chip_pc`, `slice_vliw_valid_o`, `slice_vliw_bundle_o`, valid east/west stream data, the two matrix interfaces and the VXM interface while `run_en && !all_halted`. Match readbacks on `(exec_cycles, chip)`. The passive observer, generated programs, netlists and waveforms stay in the experiment archive. The stock command alone does not regenerate the diagrams or power reports.

<a name="gate"></a>
## Gate replay and estimated power

The [matrix](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_mxm_slice.sv) and [vector](https://github.com/docluka77/groq-lpu-lpx/blob/8566f0448f83d63ff3b850439c67c897e73e0e3b/rtl/groq_vxm_slice.sv) blocks were mapped separately with Yosys 0.53+81, slang, ABC and ASAP7 RVT TT libraries. The matrix instance disables FP8 and FP16. VXM uses `P_PIPE_STAGE=0`. The ABC mapping target was 1,200 ps. VCS replay used a **10 ns** clock with no delay annotation. Neither mapping nor a successful replay establishes timing closure.

For each run, a testbench drove all chip-0 input ports from the pre-edge samples. After reset it compared all outputs before each rising edge. Standard-cell scope recording included cell pins. VCD time was rebased to zero after reset and checked against the complete cycle count. OpenSTA 2.6.0 read the five TT libraries and the VCD under `tb/dut` with a 10,000 ps clock.

| Module | Cells | Cell pin connections | Top port bits | OpenSTA annotated pins | Output bits per cycle |
|---|---:|---:|---:|---:|---:|
| MXM W | 128,292 | 430,129 | 1,583 | 431,712 | 663 |
| VXM | 25,439 | 99,237 | 1,706 | 100,943 | 795 |

The two replays cover 945 cycles each, or **1,377,810 output bit comparisons with zero differences**. These checks cover observed vectors only. They do not replace formal equivalence. Port-only activity trials were excluded. The libraries emitted warnings about timing groups originating at an output port in the SIMPLE library. Results below retain the library models as supplied.

| Seed | Module | Internal mW | Switching mW | Leakage mW | Total mW | Duration µs | Energy nJ |
|---:|---|---:|---:|---:|---:|---:|---:|
| 9101 | MXM W | 3.0410185 | 1.3434426 | 0.0133096 | 4.3977704 | 3.66 | 16.095840 |
| 9101 | VXM | 0.0844028 | 0.0076706 | 0.0029596 | 0.0950330 | 3.66 | 0.347821 |
| 9103 | MXM W | 3.8532750 | 1.8361959 | 0.0134233 | 5.7028942 | 2.73 | 15.568901 |
| 9103 | VXM | 0.0597796 | 0.0032706 | 0.0029362 | 0.0659864 | 2.73 | 0.180143 |
| 9104 | MXM W | 4.0735374 | 1.9633160 | 0.0130439 | 6.0498975 | 3.06 | 18.512686 |
| 9104 | VXM | 0.0892791 | 0.0090072 | 0.0029382 | 0.1012245 | 3.06 | 0.309747 |

Energy equals average mW × elapsed µs. Totals use unrounded reports. Estimated cell power assumes predictive 0.70 V, 25 °C TT conditions. Zero-delay simulation omits delay-dependent glitch activity. Routing capacitance, clock-tree implementation, MXM E, SRAM, link power and other chips are outside these two blocks. The **299.530 mW** [earlier vectorless estimate](../atlas/README.md#route) belongs to a reduced single-superlane top after global routing. These numbers cannot be combined or interpreted as measured silicon power.

### Input and netlist fingerprints

These SHA-256 digests identify the generated inputs or netlists in the archive. They are included to distinguish changes of program, schedule and gate mapping.

| Configuration | Artifact | SHA-256 |
|---|---|---|
| dual_ii2 | imem_load.txt | `0d9b6f2a4c9d23f81b4cbf9665a72d1d097e176968e083d34f86d8e5961b8fee` |
| dual_ii2 | sram_init.txt | `85a49ee413f7ca84617d32d15f85dad903e88a79336ad87028fba42aab3f8395` |
| dual_ii2 | expected_readback.txt | `6b6ca11ebb4ebca3e2fcf9c8eab60954504f5989ca7b44c007620bd97dac5e54` |
| dual_ii1 | imem_load.txt | `6ff5be18bac96a1e2b6c31eb1e06d7551000f4e4f8d503cd1eee79e38f0bfc45` |
| dual_ii1 | sram_init.txt | `85a49ee413f7ca84617d32d15f85dad903e88a79336ad87028fba42aab3f8395` |
| dual_ii1 | expected_readback.txt | `691dfe992b3aa0cf646996ba0489e06c431cecfe5426b10c9015612c663fd33c` |
| single_ii2 | imem_load.txt | `e2aef3285272da9ac33b6cf9309dcf8c308cefe92af393ba7d683a56e78cf168` |
| single_ii2 | sram_init.txt | `c8abed551525026c22cb52c4f5d21dbf9bc9da491757e8cf3e683f38050d7f49` |
| single_ii2 | expected_readback.txt | `a1adae1e6c4e18797ed82b2f0035c6a5af7de5e8d39e8ead613498c33f4cf4be` |
| ffn_swiglu_hwloop | imem_load.txt | `b579086eb43724d18ad4f506482d8f8124ba105fc99705a4257faf33b3d862d9` |
| ffn_swiglu_hwloop | sram_init.txt | `c73014b84670837923879fc49257bdc9e824869b3db543ebb01d7ecbd2953d51` |
| ffn_swiglu_hwloop | expected_readback.txt | `7bea6e2f362b0d6fbf0d31bd10136f2077d925f9f1e078f537cbb2365618fcbb` |
| full_transformer_layer | imem_load.txt | `af39351c3b62a887effa38671b5cc116b1766969008ef2695bc2edb88362506a` |
| full_transformer_layer | sram_init.txt | `8e6957720cbc3f98be095f53ecd42aaaba818bccaaf11fdd1d2873058f60f5ee` |
| full_transformer_layer | expected_readback.txt | `72ac2a3c87ddf712fa3c144509b19b305e5fdf6d10efcdcd6d357dd71fdc2f47` |
| mxm | mapped.v | `0518f7fbf3b5b8a53a0011916b07b98b7d06c407bee922790c0e92ee3937920b` |
| vxm | mapped.v | `886e9631485017a24ed3a6ea25947f2b24ce9cbc754f9bb9f4062a7f8a1463ca` |
