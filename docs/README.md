# Engineering documentation

[New results and twelve figures](atlas/README.md) · [十二图技术图解](atlas/README.zh-CN.md) · [Download the atlas](atlas/streaming-atlas.pdf)

[Project home](../README.md) · [中文主页](../README.zh-CN.md) · [Illustrated architecture](ARCHITECTURE.md) · [Figure sources](figures/README.md)

The diagrams cover the [engineering branch](https://github.com/docluka77/groq-lpu-lpx/tree/rgsver/uvm-regression). Links to reports absent from this checkout open the corresponding source revision on GitHub.

[Architecture audit and text-only map](ARCHITECTURE.md#evidence-map) · [Pre-placement DOT path](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/MEM_ADDRESS_PRESELECT.md)

## Reproduce a result

| Question | Where to look |
|---|---|
| What does the single-chip build enable? | [Chip, schedule and arithmetic](ARCHITECTURE.md#one-chip) · [Tool and environment setup](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/WSL_RECOVERY.md) |
| Did retiming change the program? | [MBIST, ICU and MXM change log, simulation and block LEC](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/MXM_CTRL_RETIME.md) |
| Which timing constraints are still open? | [Historical e5565ee route](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout) · [Complete dual-corner history](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/CHIP_ASAP7_DUAL_CORNER.md) |
| How does the standalone sampler compare? | [Pipeline and isolated physical results](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/SAMPLER_PIPELINE.md) |
| What remains before tapeout? | [Readiness audit](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/COMMERCIAL_READINESS_AUDIT.md) · [Cross-platform PPA history](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/GROQ_PPA_AND_GAP_ANALYSIS.md) |

## Explore the design

- [Eight-chip execution](ARCHITECTURE.md#eight-chip-regression) · [Retirement and credit accounting](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/cluster_retirement.md) · [PCS and switch review](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/pcs_and_switch_review.md)
- [Operator-level RTL benchmarks](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/LLM_OPERATOR_BENCHMARKS.md) · [Long context and larger checkpoints](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/LONG_CONTEXT_AND_LARGE_MODEL_EVAL.md) · [32K and 7B experiments](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/COMMERCIAL_32K_7B_CHIP_EVAL.md)
- [Architecture specification](GROQ_LPU_ARCHITECTURE_SPEC.md) · [Gap audit](https://github.com/docluka77/groq-lpu-lpx/blob/e5565ee5e1851ae487cbaf5dc396ef1a470c6253/docs/GROQ_ARCH_GAP_AUDIT.md) · [Public references](ARCHITECTURE.md#public-references)
- [First literature review](LITERATURE_60_SOURCES_AUDIT_AND_CROSS_VERIFICATION.md) · [Expanded source and patent review](LITERATURE_115_SOURCES_MASTER_AUDIT.md)

Historical reports cover different revisions, configurations and levels of abstraction. Match the top module, clock constraint, memory configuration and verification method before comparing numbers.
