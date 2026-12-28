"""Account for INCONCLUSIVE Formality runs without certifying equivalence.

Read all point pairs, including aborted and unverified ones. Refuse
incomplete logs, repeated points or totals inconsistent with matching.
This diagnostic is intentionally separate from all proof acceptance tests.
"""
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re
import sys

from native_bank_receipt import require, single

MODES = {"groq_native_cluster": 86765, "groq_native_lpu_link": 51183}
REPORTS = {"Passing": "passing.rpt", "Failing": "failing.rpt",
           "Aborted": "aborted.rpt", "Unverified": "remaining.rpt"}
PAIR = re.compile(r'^ +(?:Hard : +)?Ref +(\w+) +r:/WORK/(\S+)[ \t]*\n'
                  r' +Impl +(\w+) +i:/WORK/(\S+)[ \t]*$', re.M)


def group(name):
    items = name.split('/')[1:]
    if items[0] == "u_core":
        items = items[1:]
    if len(items) <= 1:
        return "(root)"
    return re.sub(r"\[\d+\]", "[]", items[0])


def inventory(path):
    hashes = {}

    def read(name):
        data = (path/name).read_bytes()
        hashes[name] = sha256(data).hexdigest()
        return data.decode()

    log = read("fm.log")
    require(re.findall("^Verification (.+)$", log, re.M) == ["INCONCLUSIVE"]
            and not re.search("^Error:", log, re.M), "expected a single inconclusive run")
    last = log.split("Verification INCONCLUSIVE")[-1]
    top = single(r"^ Reference design: r:/WORK/(\S+)", last)
    require(single(r"^ Implementation design: i:/WORK/(\S+)", last) == top, "design pair")
    matched = sum(map(int, re.findall(r"^ +(\d+) Compare points matched by",
                                      log.split("Matching Results")[-1], re.M)))
    require(matched == MODES[top], "matched count")
    seen_ref, seen_impl = set(), set()
    classes = {}
    matrix = {}
    row_files = {"a": 12, "down": 4, "ff": 22, "qkv": 8}
    row_pin = re.compile(r'groq_native_cluster/(a|down|ff|qkv)_rows\[(\d+)\]'
                         r'\.block_rf/data_i\[(\d+)\]')
    for status, name in REPORTS.items():
        n = int(single(r"^ +(\d+) "+status+" compare points", last))
        body = read(name)
        require("Reference      : r:/WORK/"+top in body and "Implementation : i:/WORK/"+top in body,
                "wrong report design")
        if n == 0:
            require("No "+status.lower()+" compare points." in body, "missing empty report")
        else:
            require(re.search("^"+str(n)+" "+status+" compare points", body, re.M), name)
        pairs = PAIR.findall(body)
        require(n == len(pairs) == len(re.findall("^ +(?:Hard : +)?Ref ", body, re.M))
                == len(re.findall("^ +Impl ", body, re.M)), "report count "+status)
        types, groups = Counter(), Counter()
        for kind, ref, ikind, impl in pairs:
            require(ref.startswith(top+"/") and impl.startswith(top+"/"), "point outside top")
            require((kind, ref) not in seen_ref and (ikind, impl) not in seen_impl, "duplicate point")
            seen_ref.add((kind, ref))
            seen_impl.add((ikind, impl))
            row = row_pin.fullmatch(ref)
            if row:
                require(kind == "BBPin", "row port type")
                file, index, bit = row[1], int(row[2]), int(row[3])
                require(index < row_files[file] and bit < 512, "row port out of range")
                # The physical row file receives either the low or the high 16 words.
                lane = 16*(index % 2)+bit//32
                matrix.setdefault(status, Counter())[lane] += 1
            types[kind] += 1
            groups[group(ref)] += 1
        classes[status] = dict(count=n, reference_types=types, reference_groups=groups)
    require(matched == len(seen_ref) == len(seen_impl), "missing points")
    if top == "groq_native_cluster":
        totals = sum(matrix.values(), Counter())
        require(totals == Counter({i: 736 for i in range(32)}), "matrix writeback pin census")
    return dict(matrix_writeback_positions=matrix, top=top, result="INCONCLUSIVE", matched=matched, breakdown=classes, sha256=hashes)


if __name__ == "__main__":
    print(json.dumps(inventory(Path(sys.argv[1])), indent=2))
