# Synopsys DC, Formality & OpenROAD Physical PPA Flow (`synth/dc_fm_openroad/`)

Reproducible full-stack synthesis, formal equivalence, and physical implementation flow for the upgraded Groq LPU RTL:

- **`dc_synth.tcl`**: Synopsys Design Compiler (`X-2025.06-SP4`) synthesis targeting `class.db` with area, timing, power, and QoR reports.
- **`fm_equiv.tcl`**: Synopsys Formality (`X-2025.06`) RTL-vs-gate equivalence verification (including explicit 2D-to-1D packed port matching for `groq_icu_slice`).
- **`openroad_pr.tcl`**: OpenROAD 2.0 physical implementation (IO-perimeter-aware floorplan, pin placement, timing-driven global placement, buffer/slew repair, legalization, CTS, setup/hold repair, global route, post-route parasitic STA & power) for both **IHP SG13G2 (130nm)** and **Nangate45 (45nm)**.
- **`run_ppa.sh`**: End-to-end resumable orchestrator (DC → Formality → Yosys `-noshare` + OpenROAD SG13G2 TT/SS → OpenROAD Nangate45).
- **`analyze_gap.py`**: Parses all real DC, Formality, OpenROAD, and OpenSTA reports into `ppa_measured.json`.

See [`docs/GROQ_PPA_AND_GAP_ANALYSIS.md`](../../docs/GROQ_PPA_AND_GAP_ANALYSIS.md) for the full measured PPA tables and itemized gap breakdown vs. Groq v1 TSP (14nm) and NVIDIA Groq 3 LPX (4nm).
