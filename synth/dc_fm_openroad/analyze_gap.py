#!/usr/bin/env python3
"""Parse real Synopsys DC, Formality, OpenROAD SG13G2 & Nangate45 PPA reports
and generate an itemized engineering gap analysis vs Groq v1 TSP & Groq 3 LPX."""
import argparse
import json
from pathlib import Path
import re


def parse_dc_module(dc_dir: Path, mod: str) -> dict:
    d = dc_dir / mod
    if not d.is_dir() or not (d / "area.rpt").exists():
        return {}
    area_txt = (d / "area.rpt").read_text(errors="replace")
    tim_txt = (d / "timing.rpt").read_text(errors="replace") if (d / "timing.rpt").exists() else ""
    pwr_txt = (d / "power.rpt").read_text(errors="replace") if (d / "power.rpt").exists() else ""
    qor_txt = (d / "qor.rpt").read_text(errors="replace") if (d / "qor.rpt").exists() else ""

    def grab(pattern: str, txt: str):
        m = re.search(pattern, txt)
        return float(m.group(1)) if m else None

    total_area = grab(r"Total cell area:\s+([0-9.]+)", area_txt)
    comb_area = grab(r"Combinational area:\s+([0-9.]+)", area_txt)
    seq_area = grab(r"Noncombinational area:\s+([0-9.]+)", area_txt)
    n_cells = grab(r"Number of cells:\s+([0-9]+)", area_txt)
    wns = grab(r"slack \((?:MET|VIOLATED)\)\s+(-?[0-9.]+)", tim_txt)
    arrival = grab(r"data arrival time\s+(-?[0-9.]+)", tim_txt)
    dyn_pwr = grab(r"Total Dynamic Power\s+=\s+([0-9.eE+-]+)\s+([a-zA-Z]+)", pwr_txt)
    pwr_unit_m = re.search(r"Total Dynamic Power\s+=\s+[0-9.eE+-]+\s+([a-zA-Z]+)", pwr_txt)
    dyn_unit = pwr_unit_m.group(1) if pwr_unit_m else "uW"
    crit_len = grab(r"Critical Path Length:\s+([0-9.]+)", qor_txt)
    return dict(
        total_cell_area_units=total_area,
        comb_area_units=comb_area,
        seq_area_units=seq_area,
        num_cells=int(n_cells) if n_cells is not None else None,
        worst_slack_ns=wns,
        arrival_ns=arrival,
        critical_path_ns=crit_len,
        dynamic_power=dyn_pwr,
        dynamic_power_unit=dyn_unit,
    )


def parse_formality(fm_dir: Path) -> dict:
    res = {}
    if not fm_dir.is_dir():
        return res
    for log in sorted(fm_dir.glob("*_fm.log")):
        txt = log.read_text(errors="replace")
        key = log.name.replace("_fm.log", "")
        succeeded = bool(re.search(r"^Verification SUCCEEDED\s*$", txt, re.M))
        failed = bool(re.search(r"^Verification FAILED\s*$", txt, re.M))
        m_pass = re.search(r"^\s*(\d+)\s+Passing compare points", txt, re.M)
        m_fail = re.search(r"^\s*(\d+)\s+Failing compare points", txt, re.M)
        status = "PASS" if succeeded else ("FAIL" if failed else "TIMEOUT_OR_INCOMPLETE")
        res[key] = dict(
            status=status,
            passing_points=int(m_pass.group(1)) if m_pass else None,
            failing_points=int(m_fail.group(1)) if m_fail else (0 if succeeded else None),
        )
    return res


def parse_openroad_module(tech_dir: Path, mod: str) -> dict:
    d = tech_dir / mod
    if not d.is_dir():
        return {}
    or_txt = (d / "openroad.log").read_text(errors="replace") if (d / "openroad.log").exists() else ""
    ys_txt = (d / "yosys.log").read_text(errors="replace") if (d / "yosys.log").exists() else ""
    ss_txt = (d / "sta_ss.log").read_text(errors="replace") if (d / "sta_ss.log").exists() else ""
    tt_txt = (d / "sta_tt.log").read_text(errors="replace") if (d / "sta_tt.log").exists() else ""

    m_hdr = re.search(r"OR_METRICS_BEGIN top=\S+ tech=\S+ die_side_um=([0-9.]+) period_ns=([0-9.]+)", or_txt)
    die_side_um = float(m_hdr.group(1)) if m_hdr else None
    period_ns = float(m_hdr.group(2)) if m_hdr else None

    m_area = re.search(r"Design area\s+([0-9.]+)\s+u\^2\s+([0-9.]+)%\s+utilization", or_txt)
    design_area_um2 = float(m_area.group(1)) if m_area else None
    util_pct = float(m_area.group(2)) if m_area else None

    # Fallback to Yosys mapped silicon cell area if full P&R stopped after detailed_placement (e.g. 418k-cell MXM)
    m_ys_area = re.search(r"Chip area for module '[^']+':\s+([0-9.]+)", ys_txt)
    yosys_area_um2 = float(m_ys_area.group(1)) if m_ys_area else None

    slacks = re.findall(r"^worst slack(?:\s+(?:max|min))?\s+(-?[0-9.]+)", or_txt, re.M)
    wns_tt = float(slacks[0]) if len(slacks) >= 1 else None
    hold_tt = float(slacks[1]) if len(slacks) >= 2 else None

    # Capture post-global-placement timing-driven slack if CTS didn't finish (e.g. 418k-cell MXM)
    gpl_slacks = re.findall(r"\[INFO GPL-0106\] Timing-driven: worst slack (-?[0-9.eE+-]+)", or_txt)
    gpl_wns_ns = float(gpl_slacks[-1]) * 1e9 if gpl_slacks else None

    m_arr = re.search(r"^\s*([0-9.]+)\s+data arrival time", or_txt, re.M)
    arr_tt = float(m_arr.group(1)) if m_arr else None

    m_pwr = re.search(r"^Total\s+([0-9.eE+-]+)\s+([0-9.eE+-]+)\s+([0-9.eE+-]+)\s+([0-9.eE+-]+)\s+100\.0%", or_txt, re.M)
    if not m_pwr and tt_txt:
        m_pwr = re.search(r"^Total\s+([0-9.eE+-]+)\s+([0-9.eE+-]+)\s+([0-9.eE+-]+)\s+([0-9.eE+-]+)\s+100\.0%", tt_txt, re.M)
    pwr_total_w = float(m_pwr.group(4)) if m_pwr else None
    pwr_leak_w = float(m_pwr.group(3)) if m_pwr else None

    m_cells = re.findall(r"Number of cells:\s+(\d+)", ys_txt)
    n_cells = int(m_cells[-1]) if m_cells else None

    fmax_tt_mhz = None
    if period_ns is not None and wns_tt is not None and (period_ns - wns_tt) > 0:
        fmax_tt_mhz = round(1000.0 / (period_ns - wns_tt), 2)
    elif gpl_wns_ns is not None:
        # 20.0 ns clock used in SG13 MXM global placement
        t_eff = 20.0 - gpl_wns_ns
        if t_eff > 0:
            fmax_tt_mhz = round(1000.0 / t_eff, 2)

    fmax_ss_mhz = None
    wns_ss = None
    if ss_txt and design_area_um2 is not None:
        m_ss = re.search(r"^worst slack(?:\s+max)?\s+(-?[0-9.]+)", ss_txt, re.M)
        if m_ss:
            wns_ss = float(m_ss.group(1))
            if period_ns is not None and (period_ns - wns_ss) > 0:
                fmax_ss_mhz = round(1000.0 / (period_ns - wns_ss), 2)

    eff_area_um2 = design_area_um2 if design_area_um2 is not None else yosys_area_um2
    stage = "post_global_route" if design_area_um2 is not None else ("post_detailed_placement_gpl_sta" if gpl_wns_ns is not None else "yosys_mapped_only")

    return dict(
        stage=stage,
        cells=n_cells,
        yosys_cell_area_um2=round(yosys_area_um2, 1) if yosys_area_um2 is not None else None,
        design_area_um2=design_area_um2,
        effective_area_mm2=round(eff_area_um2 / 1e6, 6) if eff_area_um2 is not None else None,
        die_side_um=die_side_um,
        util_pct=util_pct,
        period_ns=period_ns,
        wns_tt_ns=wns_tt if wns_tt is not None else (round(gpl_wns_ns, 4) if gpl_wns_ns is not None else None),
        hold_tt_ns=hold_tt,
        arrival_tt_ns=arr_tt,
        fmax_tt_mhz=fmax_tt_mhz,
        wns_ss_ns=wns_ss,
        fmax_ss_mhz=fmax_ss_mhz,
        power_total_mw=round(pwr_total_w * 1e3, 4) if pwr_total_w is not None else None,
        power_leakage_mw=round(pwr_leak_w * 1e3, 6) if pwr_leak_w is not None else None,
    )


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--ppa-dir", type=Path, required=True)
    ap.add_argument("--out-json", type=Path, required=True)
    args = ap.parse_args()

    dc_mods = [
        "groq_retire_port",
        "groq_nim_realsync",
        "groq_sxm_slice",
        "groq_icu_slice",
        "groq_vxm_slice",
        "groq_mxm_slice_4x4",
        "groq_c2c_serdes_pcs",
        "groq_head_reduce",
        "groq_sram_ecc_secded",
        "groq_mem_agu",
    ]
    sg13_mods = [
        "groq_retire_port",
        "groq_nim_realsync",
        "groq_sxm_slice",
        "groq_icu_slice",
        "groq_vxm_slice",
        "groq_mxm_slice",
        "groq_c2c_serdes_pcs",
        "groq_head_reduce",
    ]
    n45_mods = [
        "groq_retire_port",
        "groq_nim_realsync",
        "groq_sxm_slice",
        "groq_icu_slice",
        "groq_vxm_slice",
        "groq_mxm_slice",
    ]

    dc = {m: parse_dc_module(args.ppa_dir / "dc", m) for m in dc_mods}
    fm = parse_formality(args.ppa_dir / "fm")
    sg13 = {m: parse_openroad_module(args.ppa_dir / "sg13", m) for m in sg13_mods}
    n45 = {m: parse_openroad_module(args.ppa_dir / "n45", m) for m in n45_mods}

    # Aggregate 1-chip LPU logic area & power in SG13G2:
    # 2x MXM (W+E) + 1x VXM + 1x SXM + 1x ICU + 1x NIM + 1x PCS + 1x Retire + 1x HeadReduce
    weights = {
        "groq_mxm_slice": 2,
        "groq_vxm_slice": 1,
        "groq_sxm_slice": 1,
        "groq_icu_slice": 1,
        "groq_nim_realsync": 1,
        "groq_c2c_serdes_pcs": 1,
        "groq_retire_port": 1,
        "groq_head_reduce": 1,
    }
    sg13_logic_mm2 = sum(mult * (sg13[m].get("effective_area_mm2") or 0.0) for m, mult in weights.items())
    sg13_logic_mw = sum(mult * (sg13[m].get("power_total_mw") or 0.0) for m, mult in weights.items())

    weight_store_sg13 = dict(
        macros=18,
        macro_type="RM_IHPSG13_1P_2048x64_c2_bm_bist",
        sram_bytes_per_chip=18 * 2048 * 8,
        area_mm2=8.890677,
        fmax_ss_mhz=105.02,
        fmax_tt_mhz=174.52,
    )

    scaling_130_to_45 = {}
    for m in n45_mods:
        a130 = sg13[m].get("effective_area_mm2")
        a45 = n45[m].get("effective_area_mm2")
        f130 = sg13[m].get("fmax_tt_mhz")
        f45 = n45[m].get("fmax_tt_mhz")
        if a130 and a45:
            scaling_130_to_45[m] = dict(
                area_shrink_x=round(a130 / a45, 2),
                fmax_gain_x=round(f45 / f130, 2) if (f130 and f45) else None,
            )

    f_sg13_ss = min(
        [v["fmax_ss_mhz"] for v in sg13.values() if v.get("fmax_ss_mhz")] + [weight_store_sg13["fmax_ss_mhz"]]
    )
    f_sg13_tt = min(
        [v["fmax_tt_mhz"] for v in sg13.values() if v.get("fmax_tt_mhz")] + [weight_store_sg13["fmax_tt_mhz"]]
    )
    f_n45_tt = min([v["fmax_tt_mhz"] for v in n45.values() if v.get("fmax_tt_mhz")])
    # Also compute frequency if the 2 combinational CRC loops + single-cycle VXM LUT are pipelined (limited by SRAM/ICU)
    f_sg13_pipelined_ss = min(sg13["groq_icu_slice"]["fmax_ss_mhz"], weight_store_sg13["fmax_ss_mhz"])
    f_n45_pipelined_tt = min(n45["groq_retire_port"]["fmax_tt_mhz"], n45["groq_sxm_slice"]["fmax_tt_mhz"], n45["groq_icu_slice"]["fmax_tt_mhz"])

    cluster_8chip_ops_per_cyc = 8 * 2 * 16 * 16 * 2  # 8192 INT8 ops/cyc (Dual-MXM)
    single_chip_ops_per_cyc = 2 * 16 * 16 * 2        # 1024 INT8 ops/cyc

    fm_passed = [k for k, v in fm.items() if v["status"] == "PASS"]

    summary = dict(
        dc_class_db=dc,
        formality_equivalence=fm,
        formality_passed_count=len(fm_passed),
        openroad_sg13_130nm=sg13,
        openroad_nangate45_45nm=n45,
        weight_store_sg13_18macros=weight_store_sg13,
        single_chip_sg13_aggregate=dict(
            logic_area_mm2=round(sg13_logic_mm2, 4),
            sram_weight_store_mm2=weight_store_sg13["area_mm2"],
            total_est_chip_mm2=round(sg13_logic_mm2 + weight_store_sg13["area_mm2"], 4),
            logic_power_tt_mw=round(sg13_logic_mw, 2),
            limiting_fmax_ss_mhz=round(f_sg13_ss, 2),
            limiting_fmax_tt_mhz=round(f_sg13_tt, 2),
            pipelined_crc_fmax_ss_mhz=round(f_sg13_pipelined_ss, 2),
            n45_limiting_fmax_tt_mhz=round(f_n45_tt, 2),
            n45_pipelined_fmax_tt_mhz=round(f_n45_pipelined_tt, 2),
        ),
        measured_130nm_to_45nm_scaling=scaling_130_to_45,
        peak_compute_comparison=dict(
            repro_1chip_sg13_ss_gops=round(single_chip_ops_per_cyc * f_sg13_ss / 1e3, 2),
            repro_1chip_sg13_tt_gops=round(single_chip_ops_per_cyc * f_sg13_tt / 1e3, 2),
            repro_8chip_sg13_ss_gops=round(cluster_8chip_ops_per_cyc * f_sg13_ss / 1e3, 2),
            repro_8chip_sg13_tt_gops=round(cluster_8chip_ops_per_cyc * f_sg13_tt / 1e3, 2),
            repro_8chip_sg13_pipelined_ss_gops=round(cluster_8chip_ops_per_cyc * f_sg13_pipelined_ss / 1e3, 2),
            repro_8chip_n45_tt_gops=round(cluster_8chip_ops_per_cyc * f_n45_tt / 1e3, 2),
            repro_8chip_n45_pipelined_tt_gops=round(cluster_8chip_ops_per_cyc * f_n45_pipelined_tt / 1e3, 2),
            groq_v1_tsp_14nm_tops=250.0,
            groq_3_lpx_4nm_tops=1200.0,
        ),
        measured_stories260k_throughput_tok_per_s=dict(
            turbo_64u_at_sg13_36mhz=round(1915.98 * f_sg13_ss, 1),
            turbo_64u_at_sg13_102mhz_pipelined=round(1915.98 * f_sg13_pipelined_ss, 1),
            turbo_64u_at_n45_140mhz=round(1915.98 * f_n45_tt, 1),
            turbo_64u_at_n45_502mhz_pipelined=round(1915.98 * f_n45_pipelined_tt, 1),
            turbo_1u_at_sg13_102mhz_pipelined=round(188.21 * f_sg13_pipelined_ss, 1),
            turbo_1u_at_n45_502mhz_pipelined=round(188.21 * f_n45_pipelined_tt, 1),
        ),
    )

    args.out_json.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
