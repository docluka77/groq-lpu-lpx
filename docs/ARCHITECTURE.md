# Architecture guide

> [Native eight-slot execution](NATIVE_Q12.md) now runs the five Stories260K
> blocks without the earlier layer interpreter. All three traces match
> b13fb09. Read the [native measurements](native_layer_measured.json) for
> the new cycle counts and KV transfers.

[Project home](../README.md) · [中文主页](../README.zh-CN.md) · [All five plates as a PDF](figures/architecture.pdf) · [Local PNG and SVG copies](figures/README.md) · [PDF mirror](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/architecture.pdf)

The chip diagrams follow [`e814578`](https://github.com/docluka77/groq-lpu-lpx/commit/e8145786375322e40d6320ca93dbc0385de10b1a). The archived cluster and global-route results are labeled separately. Use the text map below if the image host is unreachable.

[1 · Chip](#one-chip)　[2 · Schedule](#scheduling)　[3 · Matrix](#matrix-slice)　[4 · Cluster](#eight-chip-regression)　[5 · Timing](#timing)　[References](#public-references)

## Evidence map

| View | Project implementation and test boundary |
|---|---|
| **1 · Chip** | APB → CSR → issue control. AXI stream → CDC → DMA → IMEM or banked SRAM. KV → optional FWHT → quantizer → commit queue. DOT and sampling use separate ports. |
| **2 · Schedule** | Position 1 reads at cycle 0 → eastbound at 1 → position 4 issues at 4 → westbound at 6 → position 3 reads at 7. This is a hand-worked example. |
| **3 · INT8** | 16 signed products per column → product registers → 8, 4, 2, 1 partial sums → 32-bit accumulator. 16 columns per matrix unit, two units per superlane. |
| **4 · Cluster** | Eight core instances with their own instruction stores and digital PCS links. Seed 9106 selects direct mode. Its three observed vectors came from chip 1. |
| **5 · Timing** | The old global route ends at APB. The later ideal-clock map ends at the DOT tree. Both miss setup. |

```text
index        0      1       2     3      4      5      6       7
slice       NIM   MEM_W    SXM   VXM   MXM_W   ICU   MXM_E   MEM_E
east         o----->o----->o----->o----->o----->o----->o----->o
west         o<-----o<-----o<-----o<-----o<-----o<-----o<-----o
```

**What comes from the publications?** The [original TSP](https://groq.humain.ai/wp-content/uploads/2020/06/ISCA-TSP.pdf#page=3) has 20 superlanes of 16 lanes each and 32 logical streams per direction per lane. This RTL groups 16 lanes into a 128-bit stream and has **16 channels per direction**. It chooses eight positions and a project-specific instruction encoding. The routed instance used one superlane. A software-scheduled fabric is the common idea. The published chip dimensions, instruction encoding and throughput are not reproduced by this evidence.

The [ISCA 2022 network](https://groq.humain.ai/groq-at-isca-2022/) and [NVIDIA's 256-LPU LPX rack](https://developer.nvidia.com/blog/inside-nvidia-groq-3-lpx-the-low-latency-inference-accelerator-for-the-nvidia-vera-rubin-platform/) describe different systems. No figure here represents their physical wiring or a vendor die photograph.

## One chip

![Control and data ports above the eight functional positions and counter-propagating register chains](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/soc.png)

**Figure 1.** The upper panel selects paths through [`groq_lpu_chip_top`](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_lpu_chip_top.sv). The lower panel expands one [`groq_lpu_top`](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_lpu_top.sv). Slice indices represent logical positions in the stream network. Their spacing conveys latency, not distance on the die.

| Path | Read the RTL | Details that affect execution |
|---|---|---|
| Control | [CSR](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_csr_ctrl.sv) · [ICU](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_icu_slice.sv) | A CTRL write samples RUN, soft reset and MBIST together. Dispatch can be inhibited while the RUN indication stays visible. Watchdog expiry and DMA interlocks can block issue. |
| Instruction loading | [AXI bridge](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_axis_dma_bridge.sv) · [DMA](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_pcie_c2c_dma.sv) · [IMEM](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_lpu_imem.sv) | With CDC enabled, the bridge crosses into the core domain. The DMA assembles one word from descriptor bits `[71:56]` and 128 payload bits. Superlane 0 supplies the slice PCs to the shared IMEM. |
| Memory | [Banked memory](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/sram_ip/groq_mem_slice.sv) · [Macro wrapper](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/sram_ip/groq_sram_macro_sp.sv) | The top decodes west and east bank occupancy. The KV path can write after optional [FWHT](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_fwht16_bf16_rotator.sv) and [quantization](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_c2c_kv_quant_rx_engine.sv). The DMA can stall when the destination is busy. |
| Network | [NIM](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_nim_realsync.sv) · [PCS](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_c2c_serdes_pcs.sv) | The wrapper selects superlane 0 for transmission. Receive traffic is presented to the superlanes. Timing and link integrity have separate checks. |
| Side engines | [Scaled dot](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_mxfp8_nvfp4_dot_engine.sv) · [Sampler](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_spec_sampler_pipe.sv) | The dot engine accepts its own operands. The sampler accepts logits and control inputs. Both expose separate top-level interfaces. |

**Reading a stream.** Each square represents channel registers. The standalone [fabric](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_stream_fabric.sv) has consume and collision-check inputs. In the [integrated core](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_lpu_top.sv#L885-L912), both consume vectors are tied low. A read leaves the token available downstream. A local injection can replace the passing token because the core asserts overwrite permission on that channel. The collision flag cannot certify every compiler schedule.

**Fetch and writes.** At depth eight the wrapper enables [registered row selection](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_lpu_chip_top.sv#L655-L676) alongside full PCs from superlane 0. The [KV commit queue](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_kv_commit.sv) tracks up to five accepted blocks, including outstanding pipeline entries. A [bank claim](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_mem_bank_claim.sv) can delay a write. The diagram groups this logic. Dedicated interfaces omit many individual control and response wires.

## Scheduling

![Five groups of instruction fields above an eight-cycle space-time diagram](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/schedule.png)

**Figure 2.** The width of each group is proportional to its bit count. The [packed struct](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_pkg.sv) defines **20 fields in one 144-bit word**. The shared IMEM presents eight such words. The [assembler](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/compiler/groq_assembler.py) and [binary packer](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/sw/groq_gbin.py) operate on this project format.

| Bits | Fields |
|---|---|
| 143–112 | Target, six functional opcodes and precision |
| 111–96 | Two input stream IDs, destination ID and direction |
| 95–72 | Barrier mask and NOP delay |
| 71–32 | Base address, stride, vector length and shift |
| 31–0 | Immediate and trace tag |

For a straight, conflict-free stream segment, the [scheduler](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/compiler/groq_deterministic_compiler.py) uses

```text
arrival = producer issue + producer latency + abs(destination slice − source slice)
```

The example assumes a preloaded weight bank and free stream slots. A read at position 1 enters the eastbound fabric one cycle later. It traverses positions 2 and 3 on the way to position 4. Those two hops require no intermediate arithmetic. At cycle 4 the MXM issues, and at cycle 6 it injects westward. The VXM can consume at cycle 7. The example stops at the VXM input. The [compiler table](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/compiler/groq_deterministic_compiler.py#L176-L189) assumes one VXM cycle, matching the cluster configuration. The chip wrapper enables a second VXM stage by default. A schedule that relies on the next VXM result must account for the selected build. The example does not prove general binary compatibility across those builds.

## Matrix slice

![One highlighted weight column expands to sixteen registered products and the 8, 4, 2, 1 reduction tree. Three consecutive operations overlap.](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/mxm.png)

**Figure 3.** The [INT8-only specialization](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_mxm_slice.sv) broadcasts sixteen signed activations across sixteen output columns. The diagram expands one column. For column `c`, the selected weight bank supplies the sixteen weights `w[r,c]`.

1. **Capture.** Each row multiplies two signed bytes into a 16-bit product. The 256 products occupy 4,096 register bits per MXM, or 8,192 across west and east. Product registers can switch on idle cycles. Reset flushes the pending valid and control state.
2. **Reduce.** Sign extension precedes the four levels of pairwise addition. Sixteen products of `−128 × −128` sum to 262,144. A signed 19-bit sum would overflow by one, so the column uses 20 bits.
3. **Commit.** Clear has priority over preload, then a valid MAC adds the sign-extended delta modulo 2³². Each lane exposes the low byte to the ordinary stream output and a separate full accumulator value. The next MAC can issue one cycle after the previous one.

The multi-precision branch registers a reduced delta. The [retiming record](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/MXM_CTRL_RETIME.md) describes the two implementations, the independent integer model, reset and wraparound cases, and the limits of the equivalence proofs.

## Eight-chip regression

![Program generation splits into package checking and simulation input files. Eight instruction stores and eight compute cores share a switch through PCS endpoints.](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/cluster.png)

**Figure 4.** The [programmable wrapper](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_programmable_cluster.sv) adds per-chip IMEM to an [eight-core cluster](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_dragonfly_8chip_cluster.sv). The cluster instantiates eight `groq_lpu_top` cores. The physical experiment in Figure 5 instantiates a single `groq_lpu_chip_top` with its control and I/O logic.

| Step | Implementation | Observable result |
|---|---|---|
| Lower | [Model compiler](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/compiler/groq_model_compiler.py) · [Preparation](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/uvm_tb/vcs/prog_cluster/prepare.py) | Layer 0 subset of Stories260K, dimension 64, head dimension 16, KV length 4 |
| Package | [GBIN](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/sw/groq_gbin.py) | Two overlays, a layer and an FFN, packaged and loaded in Python with CRC32 verification |
| Simulate | [UVM testbench](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/uvm_tb/vcs/prog_cluster/tb.sv) | Separate initialization files load the simulation. The RTL accepts instructions and SRAM pages. |
| Compare | [UVM monitor](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/uvm_tb/vcs/prog_cluster/tb.sv#L117-L146) · [Binary checks](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/synth/dc_fm_openroad/check_mxm_programs.py) | Seed 9106 checked three 128-bit values against the compiler file. The original and INT8-only builds matched on 21 program files across the suite. |

**What 569 cycles measures.** The archived `e5565ee` experiment runs an eight-core fixture with [1,024 words per slice, snapshots enabled and route mode 00](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/uvm_tb/vcs/prog_cluster/tb.sv#L49-L91). The [input generator](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/uvm_tb/vcs/prog_cluster/prepare.py#L112-L149) crops quantized weights, uses fixed normalization and rotary parameters, and generates three prior KV entries with a seeded RNG. In the [attention schedule](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/compiler/groq_model_compiler.py#L2112-L2156) the weights are LUT exponentials after subtracting the maximum. No division by their sum precedes the weighted value accumulation. The [last residual](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/compiler/groq_model_compiler.py#L2229-L2243) adds the SwiGLU result directly, without a down projection. These are workload-specific simplifications.

| Compiler checkpoint | Cycle | Destination | 128-bit readback, hexadecimal |
|---|---:|---:|---|
| Rotated Q | 199 | 1 | `fe80807b807d7da6fe80fe7f7d7f8018` |
| Attention context | 422 | 1 | `7681877e867f7f737f7f807d81867e80` |
| Final residual | 550 | 1 | `7f80a4ea7f80548f8080fbff80ff7f80` |

Both seed-9106 logs showed 1,160 IMEM writes, 333 SRAM initialization records, three matching readbacks, and zero UVM errors and fatals. The test ends at cycle 569. The [separate PyTorch checker](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/uvm_tb/vcs/prog_cluster/check.py#L91-L103) covers seeds 9101–9104 only. Three matching checkpoints establish agreement with the generated expectations at those observation points. They do not establish an end-to-end model accuracy result.

The layer case and the package are different units of measurement. The recorded 56,928 bytes and CRC32 `0x65f09872` describe the package. The cycle count describes one test case. Neither gives a tokens-per-second number for a full autoregressive model.

### Full-width cluster extension

The [Stories260K five-block path](STORIES_FULL_VLIW.md) uses a separate
[controller](../rtl/groq_vliw_layer.sv). It issues matrix tile commands to
`groq_linear32`, where the [compiled slice image](../compiler/groq_linear_vliw.py)
drives the LPUs. Returned partials pass through `groq_head_reduce` to the
controller's residual and attention buffers. Five independent KV banks hold
the per-layer prefixes. The controller sequences max subtraction, exponentiation
and normalized value reduction, then projects all 172 SwiGLU channels back
to 64. Figure 4 and the 569-cycle count above describe the earlier fixture.

## Timing

![The worst timing path and paired TT and SS slack for core, ICU, MBIST, product capture and product launch](https://cdn.jsdelivr.net/gh/docluka77/groq-lpu-lpx@14349315f8f464a122587445eba8a2fff5743ffd/docs/figures/timing.png)

**Figure 5 · historical e5565ee.** The [selected global route](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout) uses one superlane with reduced memory depth. The critical path starts at a high PC bit, crosses the IMEM bounds check, selects the east MXM operand and counts zero lanes before reaching the APB read mux. The SS endpoint is `csr_prdata_o[25]`. TT ends at bit 27.

- The point closer to zero has more setup margin. Both points are negative for every row. The directed paths can share logic, so adding their slacks would be meaningless.
- Product capture and reduction lie on opposite sides of the register boundary in Figure 3. On this route, all 8,192 product endpoints failed SS setup. The APB path also needs a separate fix.
- [Measurement data](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/synth/dc_fm_openroad/ppa_measured.json) → `mxm_ctrl_asap7_pc_fanout` → `trials` → `run == pcfix04/route`. The generator checks plotted values against this record on request. Route overflow, electrical limits, hold and setup are separate acceptance gates.

### Later design and stage

The [INT8 telemetry selector](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/rtl/groq_mxm_zero_select.sv) counts zeros for each candidate first. The older operand-mux-to-counter picture no longer describes this implementation. The [pre-placement report](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/MEM_ADDRESS_PRESELECT.md) records an ideal-clock path from `csr_dot_mode[2]` to `gen_lpx_engines.u_lpx_dot.tree_sum_comb[28]`. The table separates the stages so the difference cannot be mistaken for measured routing improvement.

| RTL / analysis | Core setup TT | Core setup SS | Evidence |
|---|---:|---:|---|
| e5565ee · global route | −2306.9355 ps | −3702.1133 ps | OpenROAD, estimated interconnect, `mxm_ctrl_asap7_pc_fanout` |
| a5fd3c1 · before placement | −955.0883 ps | −2048.9241 ps | OpenSTA, no wire RC or CTS, `mem_address_preselect.preselected` |

Both use predictive ASAP7 and a 1,200 ps core target. Neither meets setup. The later record provides no post-route or foundry signoff evidence. The [LPX verification update](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/LPX_DPI_RECOVERY.md) at e814578 changed verification collateral without changing the chip RTL.

## Public references

The drawings above are original diagrams of the repository. Use these sources for comparison with the published architectures and for their original figures.

| Primary source | What to compare |
|---|---|
| [Abts et al., ISCA 2020, Think Fast](https://groq.humain.ai/wp-content/uploads/2024/02/2020-Isca.pdf#page=5) | Figures 4 and 5 describe streaming registers and the TSP organization. The project uses a smaller slice map and its own stream counts. |
| [Abts et al., ISCA 2022, A Software-defined Tensor Streaming Multiprocessor](https://groq.humain.ai/wp-content/uploads/2023/05/GroqISCAPaper2022_ASoftwareDefinedTensorStreamingMultiprocessorForLargeScaleMachineLearning-1.pdf#page=3) | Figure 2 distinguishes chip, node, rack and network. The eight-core regression covers only the topology implemented here. |
| [NVIDIA, Inside NVIDIA Groq 3 LPX](https://developer.nvidia.com/blog/inside-nvidia-groq-3-lpx-the-low-latency-inference-accelerator-for-the-nvidia-vera-rubin-platform/) | The rack and tray illustrations put the product’s 256 LPUs in context. The RTL experiments have much smaller scope. |
| [Chen et al., IEEE JSSC 2017, Eyeriss](https://eems.mit.edu/wp-content/uploads/2016/11/eyeriss_jssc_2017.pdf#page=4) | Figure 4 illustrates the diagram convention of pairing a system view with a detailed data path. This is a visual reference only. |
