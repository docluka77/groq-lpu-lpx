# Engineering documentation

[Project home](../README.md) · [中文主页](../README.zh-CN.md) · [Illustrated architecture](ARCHITECTURE.md) · [Figure sources](figures/README.md)

For measured values, start with the [run records](../synth/dc_fm_openroad/ppa_measured.json) and follow the configuration-specific reports below.

[Architecture audit and text-only map](ARCHITECTURE.md#evidence-map) · [Pre-placement DOT path](https://github.com/docluka77/groq-lpu-lpx/blob/e8145786375322e40d6320ca93dbc0385de10b1a/docs/MEM_ADDRESS_PRESELECT.md)

## Reproduce a result

| Question | Where to look |
|---|---|
| What does the single-chip build enable? | [Chip, schedule and arithmetic](ARCHITECTURE.md#one-chip) · [Tool and environment setup](WSL_RECOVERY.md) |
| Did retiming change the program? | [MBIST, ICU and MXM change log, simulation and block LEC](MXM_CTRL_RETIME.md) |
| Which SRAM writes are supported? | [ASAP7 masks and model limits](ASAP7_SRAM_MASKS.md) · [March retention and map variation](SRAM_MARCH_RETENTION.md) |
| How does PC decode affect timing? | [IMEM predecode and top-level map comparison](IMEM_PREDECODE.md) |
| How is current-cycle INT8 telemetry checked? | [Selector RTL, proof and APB tests](MXM_ZERO_TELEMETRY.md) |
| Which timing constraints are still open? | [Historical e5565ee route](CHIP_ASAP7_DUAL_CORNER.md#pc-and-activation-fanout) · [Complete dual-corner history](CHIP_ASAP7_DUAL_CORNER.md) |
| How does the standalone sampler compare? | [Pipeline and isolated physical results](SAMPLER_PIPELINE.md) |
| What remains before tapeout? | [Readiness audit](COMMERCIAL_READINESS_AUDIT.md) · [Cross-platform PPA history](GROQ_PPA_AND_GAP_ANALYSIS.md) |

## Explore the design

- [Eight-chip execution](ARCHITECTURE.md#eight-chip-regression) · [Retirement and credit accounting](cluster_retirement.md) · [PCS and switch review](pcs_and_switch_review.md)
- [Operator-level RTL benchmarks](LLM_OPERATOR_BENCHMARKS.md) · [Long context and larger checkpoints](LONG_CONTEXT_AND_LARGE_MODEL_EVAL.md) · [32K and 7B experiments](COMMERCIAL_32K_7B_CHIP_EVAL.md)
- [Architecture specification](GROQ_LPU_ARCHITECTURE_SPEC.md) · [Gap audit](GROQ_ARCH_GAP_AUDIT.md) · [Public references](ARCHITECTURE.md#public-references)
- [First literature review](LITERATURE_60_SOURCES_AUDIT_AND_CROSS_VERIFICATION.md) · [Expanded source and patent review](LITERATURE_115_SOURCES_MASTER_AUDIT.md)

Historical reports cover different revisions, configurations and levels of abstraction. Match the top module, clock constraint, memory configuration and verification method before comparing numbers.
