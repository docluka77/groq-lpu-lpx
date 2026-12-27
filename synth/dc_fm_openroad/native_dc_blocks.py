"""Reconcile bottom-up DC references in dependency order with the macro budget."""
from hashlib import sha256
import json
import re
import argparse
from pathlib import Path


def require(ok, msg):
    if not ok:
        raise ValueError(msg)


def audit(base, first=None):
    text = (base/"dc.log").read_text()
    plan, = re.findall(r"^NATIVE_PLAN 42 (.+)$", text, re.M)
    plan = plan.split()
    require(len(plan)==len(set(plan))==42 and plan[-1]=="groq_native_cluster", "invalid plan")
    done = re.findall(r"^NATIVE_MAP_DONE (\S+)$", text, re.M)
    require(done and plan[:len(done)]==done, "dependency plan drift")
    if first is not None:
        require(1 <= first <= len(done), "invalid partial checkpoint count")
        done = done[:first]
    else:
        require(done==plan, "incomplete checkpoint set")
        require("NATIVE_MACROS_POST 944" in text and not re.search("^Error:",text,re.M), "map incomplete")
    counts = {"fakeram7_2048x39":1}
    need = {"groq_native_cluster":944, "groq_native_imem":512, "groq_native_params":80,
            "groq_native_kv":64, "groq_matvec_cluster":288, "groq_linear32":288,
            "groq_dragonfly_8chip_cluster":256, "groq_lpu_top":32, "groq_sram_macro_sp":2,
            "groq_mem_slice":16, "groq_banked_sram_W144_AW15":64,
            "groq_banked_sram_W144_AW11":4, "groq_banked_sram_W128_AW12":8,
            "groq_banked_sram_W32_AW11":1}
    blocks = []
    for name in done:
        path=base/"dc/blocks"
        ddc=(path/(name+".ddc")).read_bytes()
        report=(path/(name+".ref")).read_text()
        require("Version: X-2025.06-SP4" in report and "class.db" in text, name)
        require(ddc and f"Design : {name}\n" in report, name)
        # Wide unit and total areas can push Count and Attributes onto
        # separate continuation lines. Parse a whole reference, fail if
        # any planned child is present but not accounted for.
        children = {}
        for ref in [*plan, "fakeram7_2048x39"]:
            if not re.search(r"^"+re.escape(ref)+r"(?=\s)", report, re.M):
                continue
            require(ref in counts, f"dependency order: {name} {ref}")
            pattern = (r"^" + re.escape(ref) +
                       r"\s+[.\dEe+-]+\s+(\d+)\s+[.\dEe+-]+\s+([a-z, ]+)$")
            hits = re.findall(pattern, report, re.M)
            require(len(hits)==1, f"bad or repeated reference: {name} {ref}")
            n, attrs = hits[0]
            require("d" in {a.strip() for a in attrs.split(",")}, f"unlocked: {name} {ref}")
            children[ref] = int(n)
        shapes = {
            "groq_mxm_slice": {"groq_mxm_mul8s": 256},
            "groq_vxm_slice": {"groq_vxm_lane": 16, "groq_vxm_reduce16": 1},
            "groq_lpu_top": {"groq_mxm_slice": 2, "groq_mem_slice": 2, "groq_stream_fabric": 1,
                             "groq_vxm_slice": 1, "groq_nim_realsync": 1, "groq_sxm_slice": 1,
                             "groq_icu_slice": 1},
            "groq_dragonfly_8chip_cluster": {"groq_lpu_top": 8},
            "groq_native_cluster": {"groq_native_rows": 62, "groq_native_kv": 1,
                                    "groq_native_imem": 1, "groq_native_params": 1,
                                    "groq_linear32": 1, "groq_vxm_q12_lane": 16},
        }
        for module, expected in shapes.items():
            if name == module or name.startswith(module+"_"):
                for family, size in expected.items():
                    got = sum(n for ref,n in children.items()
                              if ref==family or ref.startswith(family+"_"))
                    require(got==size, f"{name} {family}: {got} instead of {size}")
        count = sum(counts[ref]*n for ref,n in children.items())
        expect = sum(n for prefix,n in need.items() if name==prefix or name.startswith(prefix+"_"))
        require(count==expect, f"{name} expanded count {count}, expected {expect}, references {children}")
        counts[name]=count
        blocks.append(dict(design=name, references=children, expanded_macros=count,
                           ddc_sha256=sha256(ddc).hexdigest()))
    return dict(completed=len(done), planned=len(plan), mapped=first is None,
                dc_version="X-2025.06-SP4", library="class.db",
                top="groq_native_cluster", blocks=blocks)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("base", type=Path)
    parser.add_argument("--first", type=int, help="partial evidence for the first N completed blocks")
    args = parser.parse_args()
    print(json.dumps(audit(args.base, args.first), indent=2))
