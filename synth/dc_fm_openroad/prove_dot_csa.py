"""Prove a 16-input CSA reduction against the signed-lane intermediate.

The signed intermediate needs its own 19+1 SAT and sum-cut FM checks.
Every compressor gets independent free inputs at its layer boundary.
"""
from hashlib import sha256
import json
from pathlib import Path
import re
import subprocess
import sys

LEFT = "5f76ed79f1bdddb13dee08bcb4d72d8d093a23a3bdddcd78b3f91c766b8cbd26"
CSA = "4e48a85b8a7c4d1b6f6b69b4e6a955a77078dd767da2aeeef71999054737173b"
WIDTHS = (16, 11, 8, 6, 4, 3, 2)
CUT = "  // Six 3:2 compression layers."
END = "  // 3C. Zero-Skip"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def extract(left, csa):
    require(sha256(left).hexdigest() == LEFT and sha256(csa).hexdigest() == CSA, "RTL revisions")
    src = csa.decode()
    pre, marker, post = src.partition(CUT)
    impl, boundary, rest = post.partition(END)
    require(marker and boundary, "missing reduction")
    prior = left.decode().replace("    lane16_tree_sum = '0;\n", "").replace(
        "      lane16_tree_sum = lane16_tree_sum + SUM_W'(lane16_signed[i]);\n", "").replace(
        "    lane16_tree_sum_comb = 32'(lane16_tree_sum);\n", "")
    require(prior == pre + boundary + rest, "change outside the reduction")
    return marker + impl


def miter(impl):
    # Only the 16-lane arm changes. Cut the inputs *to* each layer, not
    # the result pairs under test. Leave the assignments to output rows intact.
    first, tail = impl.split("    always_comb begin\n", 1)
    body, other = tail.split("  end else begin : gen_other_width", 1)
    rewritten = []
    for line in body.splitlines():
        key, sep, rhs = line.partition(" = ")
        if sep and not key.strip().startswith("for "):
            rhs = re.sub(r"\b([a-f])\[", r"in_\1[", rhs)
        rewritten.append(key + sep + rhs)
    source = first + "    always_comb begin\n" + "\n".join(rewritten)
    source += "\n  end else begin : gen_other_width" + other
    ports = ["input logic [31:0] lane16_signed [0:15]"]
    tests = []
    old = "lane16_signed"
    for name, n, m in zip("abcdef", WIDTHS[:-1], WIDTHS[1:], strict=True):
        require(m == 2 * (n // 3) + n % 3, "layer count")
        ports.append(f"input logic [28:0] in_{name} [0:{m-1}]")
        def term(j):
            return f"{old}[{j}][28:0]"
        for i in range(n // 3):
            pair = f"gen_csa16.{name}[{2*i}] + gen_csa16.{name}[{2*i+1}]"
            expected = " + ".join(term(3*i+j) for j in range(3))
            tests.append(f"({pair}) != ({expected})")
        for i in range(n % 3):
            tests.append(f"gen_csa16.{name}[{m-n%3+i}] != {term(n-n%3+i)}")
        old = "in_" + name
    tests.append("lane16_tree_sum_comb != 32'($signed(in_f[0] + in_f[1]))")
    ports.append(f"output logic [{len(tests)-1}:0] bad")
    sv = "module miter(\n" + ",\n".join(ports) + ");\n"
    sv += "  localparam int P_LANES=16, SUM_W=29;\n"
    sv += "  logic signed [28:0] lane16_tree_sum;\n  logic signed [31:0] lane16_tree_sum_comb;\n"
    sv += source
    for i, test in enumerate(tests):
        sv += f"  assign bad[{i}] = {test};\n"
    return sv + "endmodule\n", len(tests)


def prove(left, candidate, out):
    design = extract(left.read_bytes(), candidate.read_bytes())
    sv, count = miter(design)
    out.mkdir()
    mutated = sv.replace(")) << 1};", ")) << 2};")
    require(sv != mutated and count == 21, "mutant or check count")
    for tag, code in (("csa", sv), ("carry_fault", mutated)):
        (out / (tag + ".sv")).write_text(code)
        ys = f"read_slang --single-unit --top miter {tag}.sv\nprep -flatten -top miter\nopt -full\ncheck -assert\n"
        if tag == "csa":
            ys += "".join(f"sat -verify -prove bad[{i}] 0\n" for i in range(count))
        else:
            ys += "sat -falsify -prove bad[0] 0 -show bad\n"
        (out / (tag + ".ys")).write_text(ys)
        log = out / (tag + ".log")
        with log.open("xb") as handle:
            subprocess.run(["yosys", "-m", "slang", "-s", tag + ".ys"], cwd=out,
                           check=True, stdout=handle, stderr=subprocess.STDOUT)
        data = log.read_text()
        if tag == "csa":
            require(data.count("SAT proof finished - no model found: SUCCESS") == count, "proof count")
        else:
            require("SAT proof finished - model found: FAIL" in data, "mutant survived")
    require(extract(left.read_bytes(), candidate.read_bytes()) == design, "input changed")
    hashes = {p.name: sha256(p.read_bytes()).hexdigest() for p in sorted(out.iterdir()) if p.is_file()}
    print(json.dumps(dict(left=LEFT, candidate=CSA, compressors=14, forwarded=6, final_add=1,
                          carry_mutant_detected=True, files=hashes), indent=2))


if __name__ == "__main__":
    prove(*map(Path, sys.argv[1:]))
