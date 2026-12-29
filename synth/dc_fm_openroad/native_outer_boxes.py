"""Check instantiated boundaries independently of the Formality result."""
from collections import Counter
from pathlib import Path
import json
import re
import sys


def expected():
    sram = {f"imem/banks[{b}].bank/hard.depth[{d}].width[{w}].ram"
            for b in range(8) for d in range(16) for w in range(4)}
    sram.update(f"params/stripe[{b}].bank/hard.depth[{d}].width[{w}].ram"
                for b in range(8) for d in range(2) for w in range(4))
    sram.update(f"params/replica[{i}].bank/hard.depth[0].width[0].ram" for i in range(16))
    sram.update(f"cache/stripe[{s}].mem/gen_banks[{b}].gen_sub_macro[{i}].u_sram_macro/"
                f"gen_asap7_word.u_asap7_ram_{side}" for s in range(4) for b in range(4)
                for i in range(2) for side in ("hi", "lo"))
    rows = {"x": 4, "a": 12, "qkv": 8, "ff": 22, "down": 4}
    result = {
        "fakeram7_2048x39": sram,
        "groq_linear32_P_PROGRAM1": {"mac"},
        "groq_native_rows": {f"{name}_rows[{i}].block_rf" for name, n in rows.items() for i in range(n)},
        "groq_native_rows_W8": {f"packed_rows[{i}].block_rf" for i in range(12)},
        "groq_q12_root": {"sqrt_unit"},
        "groq_sxm_slice_P_ELEM_BITS32_P_STREAM_WIDTH512": {"sxm"},
    }
    for name, pin in [("groq_q12_div", "divide"), ("groq_q12_exp", "expo"),
                      ("groq_vxm_q12_lane", "lane")]:
        result[name] = {f"arithmetic[{i}].{pin}" for i in range(16)}
    return result


def imem_dc_name(name):
    """Apply DC change_names only to the new IMEM instance path."""
    if name.startswith("imem/"):
        return re.sub(r"[.\[\]]", "_", name)
    return name


def check(text, *, prefetch=False, after_svf=False):
    paths = expected()
    groups = re.findall(r"^(\S[^\n]*)\n\s*Instances : (\d+)(?: of (\d+))?", text, re.M)
    counts = Counter((" ".join(k.split()), int(n), int(t or 0)) for k, n, t in groups if int(n))
    if counts != Counter({("s "+k, len(v), len(v)): 2 for k, v in paths.items()}):
        raise ValueError("unexpected black box count or type")
    instances = Counter()
    label = None
    for line in text.splitlines():
        if re.fullmatch(r"s +\S+", line):
            label = line.split()[1]
        match = re.fullmatch(r" +([ri]):/WORK/groq_native_cluster/(\S+) *", line)
        if match:
            instances[match[1], label, match[2]] += 1
    target = Counter((s, k, imem_dc_name(v) if prefetch and (s == "i" or after_svf) else v)
                     for s in "ri" for k, names in paths.items() for v in names)
    if len(target) != 1538 or instances != target:
        raise ValueError("wrong instance binding or duplicate path")
    return {name:len(entries) for name, entries in paths.items()}


if __name__ == "__main__":
    for filename in sys.argv[1:]:
        print(json.dumps(check(Path(filename).read_text()), sort_keys=True))
