# Architecture guide

[Project home](../README.md) · [中文主页](../README.zh-CN.md) · [All five plates as a PDF](figures/architecture.pdf) · [Editable sources](figures/README.md)

These diagrams describe the implementation at [`e5565ee`](https://github.com/docluka77/groq-lpu-lpx/commit/e5565ee5e1851ae487cbaf5dc396ef1a470c6253). Read them in order to follow data from the host, through a scheduled instruction and a matrix operation, to a checked result. The final plate shows where timing limits the routed configuration.

[1 · Chip](#one-chip)　[2 · Schedule](#scheduling)　[3 · Matrix](#matrix-slice)　[4 · Cluster](#eight-chip-regression)　[5 · Timing](#timing)　[References](#public-references)

## One chip

![Control and data ports above the eight functional positions and counter-propagating register chains](figures/soc.svg)

**Figure 1.** The upper panel selects paths through [`groq_lpu_chip_top`](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_lpu_chip_top.sv). The lower panel expands one [`groq_lpu_top`](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_lpu_top.sv). Slice indices represent logical positions in the stream network. Their spacing conveys latency, not distance on the die.

| Path | Read the RTL | Details that affect execution |
|---|---|---|
| Control | [CSR](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_csr_ctrl.sv) · [ICU](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_icu_slice.sv) | A CTRL write samples RUN, soft reset and MBIST together. Dispatch can be inhibited while the RUN indication stays visible. Watchdog expiry and DMA interlocks can block issue. |
| Instruction loading | [AXI bridge](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_axis_dma_bridge.sv) · [DMA](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_pcie_c2c_dma.sv) · [IMEM](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_lpu_imem.sv) | With CDC enabled, the bridge crosses into the core domain. The DMA assembles one word from descriptor bits `[71:56]` and 128 payload bits. Superlane 0 supplies the slice PCs to the shared IMEM. |
| Memory | [Banked memory](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/sram_ip/groq_mem_slice.sv) · [Macro wrapper](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/sram_ip/groq_sram_macro_sp.sv) | The top decodes west and east bank occupancy. The KV path can write after optional [FWHT](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_fwht16_bf16_rotator.sv) and [quantization](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_c2c_kv_quant_rx_engine.sv). The DMA can stall when the destination is busy. |
| Network | [NIM](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_nim_realsync.sv) · [PCS](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_c2c_serdes_pcs.sv) | The wrapper selects superlane 0 for transmission. Receive traffic is presented to the superlanes. Timing and link integrity have separate checks. |
| Side engines | [Scaled dot](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_mxfp8_nvfp4_dot_engine.sv) · [Sampler](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_spec_sampler_pipe.sv) | The dot engine accepts its own operands. The sampler accepts logits and control inputs. Both expose separate top-level interfaces. |

Each small square on a fabric row stands for a bank of channel registers. At every position the [fabric](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_stream_fabric.sv) forwards an unconsumed token unless a new injection replaces it. An injection onto a valid, unconsumed channel without overwrite permission raises a collision. The diagram shows both directions at every position, including the ICU position where a token can pass through.

## Scheduling

![Five groups of instruction fields above an eight-cycle space-time diagram](figures/schedule.svg)

**Figure 2.** The width of each group is proportional to its bit count. The [packed struct](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_pkg.sv) defines **20 fields in one 144-bit word**. The shared IMEM presents eight such words. The [assembler](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/compiler/groq_assembler.py) and [binary packer](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/sw/groq_gbin.py) operate on this project format.

| Bits | Fields |
|---|---|
| 143–112 | Target, six functional opcodes and precision |
| 111–96 | Two input stream IDs, destination ID and direction |
| 95–72 | Barrier mask and NOP delay |
| 71–32 | Base address, stride, vector length and shift |
| 31–0 | Immediate and trace tag |

For a straight, conflict-free stream segment, the [scheduler](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/compiler/groq_deterministic_compiler.py) uses

```text
arrival = producer issue + producer latency + abs(destination slice − source slice)
```

The example assumes a preloaded weight bank and free stream slots. A read at position 1 enters the eastbound fabric one cycle later. It traverses positions 2 and 3 on the way to position 4. Those two hops require no intermediate arithmetic. At cycle 4 the MXM issues, and at cycle 6 it injects westward. The VXM can consume at cycle 7. The example stops there because the VXM output latency depends on the selected pipeline configuration.

## Matrix slice

![One highlighted weight column expands to sixteen registered products and the 8, 4, 2, 1 reduction tree. Three consecutive operations overlap.](figures/mxm.svg)

**Figure 3.** The [INT8-only specialization](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_mxm_slice.sv) broadcasts sixteen signed activations across sixteen output columns. The diagram expands one column. For column `c`, the selected weight bank supplies the sixteen weights `w[r,c]`.

1. **Capture.** Each row multiplies two signed bytes into a 16-bit product. The 256 products occupy 4,096 register bits per MXM, or 8,192 across west and east. Product registers can switch on idle cycles. Reset flushes the pending valid and control state.
2. **Reduce.** Sign extension precedes the four levels of pairwise addition. Sixteen products of `−128 × −128` sum to 262,144. A signed 19-bit sum would overflow by one, so the column uses 20 bits.
3. **Commit.** Clear has priority over preload, then a valid MAC adds the sign-extended delta modulo 2³². Each lane exposes the low byte to the ordinary stream output and a separate full accumulator value. The next MAC can issue one cycle after the previous one.

The multi-precision branch registers a reduced delta. The [retiming record](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/MXM_CTRL_RETIME.md) describes the two implementations, the independent integer model, reset and wraparound cases, and the limits of the equivalence proofs.

## Eight-chip regression

![Program generation splits into package checking and simulation input files. Eight instruction stores and eight compute cores share a switch through PCS endpoints.](figures/cluster.svg)

**Figure 4.** The [programmable wrapper](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_programmable_cluster.sv) adds per-chip IMEM to an [eight-core cluster](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/rtl/groq_dragonfly_8chip_cluster.sv). The cluster instantiates eight `groq_lpu_top` cores. The physical experiment in Figure 5 instead instantiates a single `groq_lpu_chip_top` with its control and I/O logic.

| Step | Implementation | Observable result |
|---|---|---|
| Lower | [Model compiler](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/compiler/groq_model_compiler.py) · [Preparation](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/uvm_tb/vcs/prog_cluster/prepare.py) | Layer 0 subset of Stories260K, dimension 64, head dimension 16, KV length 4 |
| Package | [GBIN](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/sw/groq_gbin.py) | Two overlays, a layer and an FFN, packaged and loaded in Python with CRC32 verification |
| Simulate | [UVM testbench](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/uvm_tb/vcs/prog_cluster/tb.sv) | Separate initialization files load the simulation. The RTL accepts instructions and SRAM pages. |
| Compare | [Readback checker](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/uvm_tb/vcs/prog_cluster/check.py) · [Binary checks](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/synth/dc_fm_openroad/check_mxm_programs.py) | 569 cycles and three readbacks in the layer case. Both builds matched on 21 files across the comparisons. |

The layer case and the package are different units of measurement. The recorded 56,928 bytes and CRC32 `0x65f09872` describe the package. The cycle count describes one test case. Neither gives a tokens-per-second number for a full autoregressive model.

## Timing

![The worst timing path and paired TT and SS slack for core, ICU, MBIST, product capture and product launch](figures/timing.svg)

**Figure 5.** The [selected global route](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout) uses one superlane with reduced memory depth. The critical path starts at a high PC bit, crosses the IMEM bounds check, selects the east MXM operand and counts zero lanes before reaching the APB read mux. The SS endpoint is `csr_prdata_o[25]`. TT ends at bit 27.

- The point closer to zero has more setup margin. Both points are negative for every row. The directed paths can share logic, so adding their slacks would be meaningless.
- Product capture and reduction lie on opposite sides of the register boundary in Figure 3. All 8,192 product endpoints still fail SS setup. The APB path also needs a separate fix.
- [Measurement data](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/synth/dc_fm_openroad/ppa_measured.json) → `mxm_ctrl_asap7_pc_fanout` → `trials` → `run == pcfix04/route`. The generator checks plotted values against this record on request. Route overflow, electrical limits, hold and setup are separate acceptance gates.

## Public references

The drawings above are original diagrams of the repository. Use these sources for comparison with the published architectures and for their original figures.

| Primary source | What to compare |
|---|---|
| [Abts et al., ISCA 2020, Think Fast](https://groq.humain.ai/wp-content/uploads/2024/02/2020-Isca.pdf#page=5) | Figures 4 and 5 describe streaming registers and the TSP organization. The project uses a smaller slice map and its own stream counts. |
| [Abts et al., ISCA 2022, A Software-defined Tensor Streaming Multiprocessor](https://groq.humain.ai/wp-content/uploads/2023/05/GroqISCAPaper2022_ASoftwareDefinedTensorStreamingMultiprocessorForLargeScaleMachineLearning-1.pdf#page=3) | Figure 2 distinguishes chip, node, rack and network. The eight-core regression covers only the topology implemented here. |
| [NVIDIA, Inside NVIDIA Groq 3 LPX](https://developer.nvidia.com/blog/inside-nvidia-groq-3-lpx-the-low-latency-inference-accelerator-for-the-nvidia-vera-rubin-platform/) | The rack and tray illustrations put the product’s 256 LPUs in context. The RTL experiments have much smaller scope. |
| [Chen et al., IEEE JSSC 2017, Eyeriss](https://eems.mit.edu/wp-content/uploads/2016/11/eyeriss_jssc_2017.pdf#page=4) | Figure 4 illustrates the diagram convention of pairing a system view with a detailed data path. This is a visual reference only. |
