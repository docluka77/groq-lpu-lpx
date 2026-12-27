"""Share repeated, elaborated Yosys / Slang module *definitions*.

For the post-proc RTLIL of the native cluster only. Keep all instance
names, port connections, processes, parameters and attributes intact.
Write original byte strings except for module types of equivalent children.
Check equality with full keys, never hash equality alone.
"""
import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import re

TOP = br"\groq_native_cluster"
RAM = br"\fakeram7_2048x39"
MOD = re.compile(br"^module (\\\S+)\n", re.M)
CHILD = re.compile(br"^  cell (\\\S+) ", re.M)
# Only these private pass-generated names may be alpha-renamed, and only
# when each token is declared in this body. All other identifiers are exact.
LOCAL = re.compile(br"(?<= )\$(?:procmux\$\d+(?:_[A-Za-z0-9]+)?|auto\$[a-zA-Z0-9_.:/]+\$\d+)(?=\s|$)")
DECL = re.compile(br"^  (?:wire(?: width \d+)?|cell \$\S+) (\$\S+)$", re.M)
GENERATED = re.compile(br"^  (?:  )?(?:attribute|parameter) .*\$(?:auto|procmux)\$", re.M)


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def key(body):
    if b"$auto$" not in body and b"$procmux$" not in body:
        return body
    if GENERATED.search(body):
        return body
    names = {}
    def number(m):
        return names.setdefault(m[0], b"\0" + str(len(names)).encode())
    candidate = LOCAL.sub(number, body)
    if names.keys() <= set(DECL.findall(body)):
        return candidate
    return body


def load(path):
    data = path.read_bytes()
    require(b"\0" not in data and b"\n  process " not in data, "need plain post-proc RTLIL")
    preamble, body = data.split(b"\nattribute ", 1)
    require(b"module " not in preamble and b"autoidx " in preamble, "unexpected preamble")
    modules = {}
    for section in (b"attribute " + body).split(b"\nend\n"):
        if not section:
            continue
        (match,) = MOD.finditer(section)
        name = match[1]
        require(name not in modules and (name in (TOP, RAM) or
                b"$groq_native_cluster." in name), name)
        modules[name] = (section[:match.start()], section[match.end():])
    require(TOP in modules and RAM in modules, "missing root or RAM")
    return preamble + b"\n", modules


def expand(modules):
    memo = {}
    def count(name):
        if name not in memo:
            counts = Counter([name.split(b"$")[0]])
            for child in CHILD.findall(modules[name][1]):
                counts.update(count(child))
            memo[name] = counts
        return memo[name]
    total = count(TOP)
    require(len(memo) == len(modules), "unreachable modules")
    require(total[RAM] == 944, "lost SRAMs")
    return total


def compress(src, dst):
    prefix, modules = load(src)
    before = expand(modules)
    seen, mapping, shared = {}, {}, {}
    def visit(name):
        if name not in mapping:
            attrs, body = modules[name]
            body = CHILD.sub(lambda m: b"  cell " + visit(m[1]) + b" ", body)
            ident = (attrs, name.split(b"$")[0], key(body))
            rep = seen.setdefault(ident, name)
            if rep == name:
                shared[name] = (attrs, body)
            mapping[name] = rep
        return mapping[name]
    require(visit(TOP) == TOP and mapping[RAM] == RAM, "changed top or macro")
    require(before == expand(shared), "hierarchy count drift")
    with dst.open("xb") as out:
        out.write(prefix)
        for name, (attrs, body) in shared.items():
            out.write(attrs + b"module " + name + b"\n" + body + b"\nend\n")
    # Check every original occurrence against the selected output module.
    _, actual = load(dst)
    require(shared == actual, "serialization drift")
    for name, (attrs, body) in modules.items():
        a, b = actual[mapping[name]]
        body = CHILD.sub(lambda m: b"  cell " + mapping[m[1]] + b" ", body)
        require(attrs == a and (body == b or key(body) == key(b)), name)
    return dict(original=len(modules), shared=len(shared), instances=sum(before.values())-1,
                macros=before[RAM], sha256={p.name:sha256(p.read_bytes()).hexdigest() for p in [src,dst]})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("dest", type=Path)
    args = parser.parse_args()
    print(json.dumps(compress(args.source, args.dest), indent=2))
