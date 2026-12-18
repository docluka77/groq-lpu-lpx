#!/usr/bin/env python3
"""Extract pure behavioral Verilog cell definitions from an IHP SG13G2 Liberty (.lib) file.

Why this exists:
  The foundry simulation model (`sg13g2_stdcell.v`) references 6 vendor UDP primitives
  (`ihp_mux2`, `ihp_mux4`, `ihp_dff_r_1`, `ihp_dff_sr_1`, `ihp_latch`, `ihp_latch_r`)
  that are omitted in the public view, causing Synopsys Formality (`fm_shell`) to fail
  with black-box errors when verifying Yosys/OpenROAD SG13G2 silicon netlists.

  This script parses the official Liberty `.lib` truth functions (`function : "..."`)
  and `ff (...)` state declarations directly to emit a clean, UDP-free behavioral
  Verilog cell library suitable for `FM_SG13_FUNC_V` in `synth/dc_fm_openroad/fm_equiv.tcl`.
"""

import argparse
import re
from pathlib import Path


def lib_expr_to_verilog(expr: str) -> str:
    """Convert a Liberty boolean expression into Verilog operator syntax."""
    s = expr.strip().strip('"').strip()
    if s in ("0", "1"):
        return f"1'b{s}"
    # Liberty uses: ! or ' (postfix NOT), & or * or whitespace (AND), | or + (OR), ^ (XOR)
    # Handle postfix invert `X'` -> `(~X)` repeatedly
    while "'" in s:
        s = re.sub(r"([A-Za-z0-9_]+|\([^()]+\))'", r"(~\1)", s)
    s = s.replace("!", "~").replace("*", " & ").replace("+", " | ")
    # Insert '&' between adjacent tokens (e.g. "A B" or ") (" or "A ~B")
    toks = re.findall(r"[A-Za-z_][A-Za-z0-9_]*|[()~&|^]", s)
    out = []
    for t in toks:
        if out:
            prev = out[-1]
            prev_val = prev not in ("(", "~", "&", "|", "^")
            cur_val = t not in (")", "&", "|", "^")
            if prev_val and cur_val:
                out.append("&")
        out.append(t)
    return " ".join(out)


def parse_liberty_cells(lib_text: str):
    """Yield (cell_name, body_text) for every cell(...) block in a Liberty file."""
    pat = re.compile(r"\bcell\s*\(\s*\"?([A-Za-z0-9_]+)\"?\s*\)\s*\{")
    pos = 0
    while True:
        m = pat.search(lib_text, pos)
        if not m:
            break
        name = m.group(1)
        start = m.end()
        depth = 1
        i = start
        n = len(lib_text)
        while i < n and depth > 0:
            ch = lib_text[i]
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
            i += 1
        yield name, lib_text[start : i - 1]
        pos = i


def extract_pins_and_ff(body: str):
    """Extract inputs, outputs (with Liberty function), and optional ff(...) block."""
    inputs = []
    outputs = []  # list of (pin_name, func_str)
    ff_info = None

    ff_m = re.search(r"\bff\s*\(\s*\"?([A-Za-z0-9_]+)\"?\s*,\s*\"?([A-Za-z0-9_]+)\"?\s*\)\s*\{([^}]*)\}", body, re.S)
    if ff_m:
        iq, iqn, ff_body = ff_m.group(1), ff_m.group(2), ff_m.group(3)
        def _field(key):
            fm = re.search(rf"\b{key}\s*:\s*\"([^\"]+)\"", ff_body)
            return fm.group(1).strip() if fm else None
        ff_info = {
            "iq": iq,
            "iqn": iqn,
            "next_state": _field("next_state"),
            "clocked_on": _field("clocked_on"),
            "clear": _field("clear"),
            "preset": _field("preset"),
        }

    pin_pat = re.compile(r"\bpin\s*\(\s*\"?([A-Za-z0-9_]+)\"?\s*\)\s*\{")
    pos = 0
    while True:
        pm = pin_pat.search(body, pos)
        if not pm:
            break
        pname = pm.group(1)
        start = pm.end()
        depth = 1
        i = start
        while i < len(body) and depth > 0:
            if body[i] == "{":
                depth += 1
            elif body[i] == "}":
                depth -= 1
            i += 1
        pbody = body[start : i - 1]
        dir_m = re.search(r"\bdirection\s*:\s*([a-z]+)", pbody)
        if dir_m:
            d = dir_m.group(1)
            if d == "input":
                inputs.append(pname)
            elif d == "output":
                fn_m = re.search(r"\bfunction\s*:\s*\"([^\"]+)\"", pbody)
                outputs.append((pname, fn_m.group(1) if fn_m else None))
        pos = i
    return inputs, outputs, ff_info


def emit_cell_verilog(name: str, inputs, outputs, ff_info) -> str:
    ports = inputs + [p for p, _ in outputs]
    lines = [f"module {name} ({', '.join(ports)});"]
    for inp in inputs:
        lines.append(f"  input {inp};")
    for outp, _ in outputs:
        lines.append(f"  output {outp};")

    if ff_info:
        iq = ff_info["iq"]
        iqn = ff_info["iqn"]
        clk = lib_expr_to_verilog(ff_info["clocked_on"] or "CLK")
        nxt = lib_expr_to_verilog(ff_info["next_state"] or "D")
        clr = ff_info["clear"]
        pre = ff_info["preset"]
        lines.append(f"  reg {iq};")
        lines.append(f"  wire {iqn} = ~{iq};")
        sens = [f"posedge {clk.replace('~', '').strip()}"]
        conds = []
        if clr:
            c_v = lib_expr_to_verilog(clr)
            c_sig = re.sub(r"[~() ]", "", c_v)
            if "~" in c_v:
                sens.append(f"negedge {c_sig}")
            else:
                sens.append(f"posedge {c_sig}")
            conds.append((c_v, "1'b0"))
        if pre:
            p_v = lib_expr_to_verilog(pre)
            p_sig = re.sub(r"[~() ]", "", p_v)
            if "~" in p_v:
                sens.append(f"negedge {p_sig}")
            else:
                sens.append(f"posedge {p_sig}")
            conds.append((p_v, "1'b1"))
        lines.append(f"  always @({' or '.join(sens)}) begin")
        if not conds:
            lines.append(f"    {iq} <= {nxt};")
        else:
            for idx, (c_expr, val) in enumerate(conds):
                kw = "if" if idx == 0 else "else if"
                lines.append(f"    {kw} ({c_expr}) {iq} <= {val};")
            lines.append(f"    else {iq} <= {nxt};")
        lines.append("  end")

    for outp, fn in outputs:
        if fn is not None:
            lines.append(f"  assign {outp} = {lib_expr_to_verilog(fn)};")
    lines.append("endmodule\n")
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser(description="Generate UDP-free behavioral Verilog cell library from SG13G2 Liberty.")
    ap.add_argument("--lib", required=True, help="Path to sg13g2_stdcell_typ_1p20V_25C.lib")
    ap.add_argument("--out", required=True, help="Output Verilog path (for FM_SG13_FUNC_V)")
    args = ap.parse_args()

    lib_text = Path(args.lib).read_text(encoding="utf-8", errors="ignore")
    chunks = ["// Auto-generated pure functional SG13G2 stdcell library for Synopsys Formality\n"]
    count = 0
    for name, body in parse_liberty_cells(lib_text):
        inputs, outputs, ff_info = extract_pins_and_ff(body)
        if not outputs:
            continue
        # Skip latch/special clock-gating cells lacking pure combinational/ff definition
        if any(fn is None for _, fn in outputs) and not ff_info:
            continue
        chunks.append(emit_cell_verilog(name, inputs, outputs, ff_info))
        count += 1
    Path(args.out).write_text("\n".join(chunks), encoding="utf-8")
    print(f"GENERATED {count} SG13G2 functional cells -> {args.out}")


if __name__ == "__main__":
    main()
