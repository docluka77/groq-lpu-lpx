# Synopsys DC, Formality & OpenROAD Physical PPA Flow (`synth/dc_fm_openroad/`)

Reproducible full-stack synthesis, **10/10 Synopsys Formality formal equivalence**, and **OpenROAD 2.0 physical implementation** flow for the production-hardened Groq LPU RTL:

- **`dc_synth.tcl`**: Synopsys Design Compiler (`X-2025.06-SP4`) synthesis targeting `class.db` with area, timing, power, QoR reports, fast structural mapping (`DC_FAST_MAP=1`), optional SVF export (`DC_SVF=1`), and multi-level bottom-up hierarchical preservation (`DC_KEEP_HIER`).
- **`fm_equiv.tcl`**: Synopsys Formality (`X-2025.06`) RTL-vs-gate equivalence verification supporting:
  - Direct DC `class.db` equivalence (`FM_LIB_MODE=dc_db`)
  - Cross-tool Yosys/OpenROAD SG13G2 130nm silicon netlist equivalence (`FM_LIB_MODE=sg13_v` + `FM_SG13_FUNC_V`)
  - Multi-level bottom-up hierarchical proofs (`FM_HIER_LEAF`, proving every leaf sub-module to `Verification SUCCEEDED` before composing it into its parent — zero unverified black boxes)
  - Explicit 2D-to-1D packed port matching (`groq_icu_slice`, `groq_head_reduce`)
- **`gen_sg13_func_lib.py`**: Parses the official IHP SG13G2 Liberty `.lib` truth functions and flip-flop state definitions to emit a UDP-free pure behavioral Verilog library (`FM_SG13_FUNC_V`) for cross-tool Formality signoff.
- **`openroad_pr.tcl`**: OpenROAD 2.0 physical implementation (IO-perimeter-aware floorplan, pin placement, timing-driven global placement, buffer/slew repair, legalization, CTS, setup/hold repair with configurable `OR_REPAIR_TNS`, global route, parasitic extraction, post-route STA & power) for **IHP SG13G2 (130nm TT/SS)** and **Nangate45 (45nm TT)**.
- **`run_ppa.sh`** & **`analyze_gap.py`**: Resumable orchestrator and report parser populating `ppa_measured.json`.

See [`docs/GROQ_PPA_AND_GAP_ANALYSIS.md`](../../docs/GROQ_PPA_AND_GAP_ANALYSIS.md) for the complete **10/10 Formality (26,170 / 26,170 compare points)**, SG13G2 130nm, Nangate45 45nm, single-die `groq_lpu_chip_top` (753,500 cells), and before/after P0+P1+P1.5+P2+P3 tables.
