"""Check both proof boundaries. A matching report alone is never a pass."""
from collections import Counter
from pathlib import Path
import json
import re
import sys


def require(ok, message):
    if not ok:
        raise ValueError(message)


def check_boundary(mode, *, guided=False):
    top = {"mat": "groq_linear32_P_PROGRAM1", "lpu": "groq_native_lpu_link"}[mode]
    expected = {"fakeram7_2048x39": 32}
    if mode == "mat":
        expected["groq_native_lpu_link"] = 8
        paths = {f"engine/cluster/gen_chip[{i}].u_lpu" for i in range(8)}
        paths.update(f"engine/compiled.kernel[{i}].bank/hard.depth[0].width[{j}].ram"
                     for i in range(8) for j in range(4))
    else:
        paths = {f"u_core/u_mem_{side}/gen_banks[{i}].gen_sub_macro[{j}].u_sram_macro/"
                 f"gen_asap7_word.u_asap7_ram_{half}" for side in "we"
                 for i in range(4) for j in range(2) for half in ("lo", "hi")}
    for report in ("pre_match_boxes.rpt", "black_boxes.rpt"):
        text = Path(report).read_text()
        groups = re.findall(r"^(\S[^\n]*)\n\s*Instances : (\d+)(?: of (\d+))?", text, re.M)
        actual = Counter((" ".join(label.split()), n, total) for label, n, total in groups if int(n))
        require(actual == Counter({("s "+k, str(v), str(v)): 2 for k, v in expected.items()}),
                (report, actual))
        for side in ("r", "i"):
            instances = re.findall(r"^ +"+side+r":/WORK/"+top+r"/(\S+)", text, re.M)
            require(len(instances) == len(paths) and set(instances) == paths,
                    (report, side, sorted(paths ^ set(instances))[:3]))
    text = Path("unmatched.rpt").read_text()
    if mode == "mat" or guided:
        require("No unmatched points." in text.splitlines(), "unmatched "+mode+" points")
    else:
        edges = set()
        for direction, idx in [("east", 0), ("west", 7)]:
            base = f"r:/WORK/{top}/u_core/u_stream_fabric/{direction}"
            for channel in range(16):
                edges.add(f"{base}_valid_q_reg[{idx}][{channel}]")
                edges.update(f"{base}_data_q_reg[{idx}][{channel}][{b}]" for b in range(128))
        found = re.findall(r"^\s*Ref +DFF0X +(\S+)", text, re.M)
        require(len(found) == 4128 and set(found) == edges and
                "4128 Unmatched points (4128 reference, 0 implementation)" in text,
                "unexpected unmatched LPU registers")
    return top, expected


def report(mode):
    top, expected = check_boundary(mode)
    log = Path("fm.log").read_text()
    for line in ["BOUNDARY_OK "+top, "Verification SUCCEEDED", "FM_EQUIV_PASS top="+top]:
        require(log.splitlines().count(line) == 1, line)
    require(not re.search(r"^Error:|^Verification (?:FAILED|INCONCLUSIVE)", log, re.M), "FM error")
    passing, = re.findall(r"^ +(\d+) Passing compare points", log, re.M)
    passing = int(passing)
    last = log.split("Matching Results")[-1]
    mapped = sum(map(int, re.findall(r"^ +(\d+) Compare points matched by", last, re.M)))
    require(mapped == passing > 0, "unproven matched points")
    require("0(0) Unmatched reference(implementation) primary inputs, black-box outputs" in last,
            "unmatched inputs")
    print(json.dumps(dict(top=top, black_boxes_per_side=expected, passing=passing,
                          unmatched_reference=4128 if mode == "lpu" else 0, unmatched_implementation=0)))


if __name__ == "__main__":
    report(sys.argv[1])
