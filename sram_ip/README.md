# SRAM and memory subsystem RTL

This directory models 72-bit codewords, banked single-port storage, a
spare row, March testing and power-state control. The active chip has
separate west and east memory slices. Bank count and depth are parameters.
The reduced physical experiments use four banks per slice. This repository
contains RTL and interfaces to external memory models. It supplies no
foundry bitcell, memory compiler, silicon characterization or vendor RTL.

| Module | Function | Prior references |
|---|---|---|
| [SECDED](groq_sram_ecc_secded.sv) | Hamming (72,64) encoder, syndrome, single-error correction and double-error detection | [S01], [S17] (US11023315B2) |
| [AGU](groq_mem_agu.sv) | Linear, 2D strided, ring and gather addressing | [S01], [S16] (US10949198B2) |
| [Single-port wrapper](groq_sram_macro_sp.sv) | Inferred storage, SG13G2 or predictive ASAP7 binding, spare and March C− | [S01], [S104] |
| [Memory slice](groq_mem_slice.sv) | Per-bank arbitration, two address generators, ECC and 128-bit stream access | [S01], [S17] (US11023315B2) |
| [Scrubber](groq_sram_controller_scrubber.sv) | Patrol, correction and writeback control | [S17], [S105] |

See [March retention](../docs/SRAM_MARCH_RETENTION.md) for the sleep
contract and [ASAP7 byte enables](../docs/ASAP7_SRAM_MASKS.md) for the
two binding choices. The chip currently writes whole words. Partial raw
codeword writes do not automatically recompute ECC for merged data.
