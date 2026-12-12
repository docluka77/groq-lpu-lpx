# Architecture Specification & 115-Source Literature/Patent Audit (`docs/`)

| Document | Description |
| :--- | :--- |
| [`GROQ_LPU_ARCHITECTURE_SPEC.md`](GROQ_LPU_ARCHITECTURE_SPEC.md) | Complete microarchitectural specification: 8-slice spatial superlane topology, 20-field `144-bit` VLIW ISA (`groq_vliw_instr_t`), 44-bank SRAM + `Hamming(72,64)` SECDED, `RealSync` deskew & 256-LPX Dragonfly fabric |
| [`LITERATURE_115_SOURCES_MASTER_AUDIT.md`](LITERATURE_115_SOURCES_MASTER_AUDIT.md) | Master 115-source (`[S01]`–`[S115]`) line-by-line cross-verification against ISCA 2020/2022, ASPLOS 2023, 24 US Patents & NVIDIA GTC 2026 disclosures |
| [`LITERATURE_60_SOURCES_AUDIT_AND_CROSS_VERIFICATION.md`](LITERATURE_60_SOURCES_AUDIT_AND_CROSS_VERIFICATION.md) | Wave-1 60-source architectural & RTL traceability audit |

- [Eight-chip retirement and autonomous causal block](cluster_retirement.md)
