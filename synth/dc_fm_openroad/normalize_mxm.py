"""Emit a proof-only carry-save form for the 16-way, 20-bit reduction.

Use the compressor ordering seen in Yosys 0.53+81 maccmap. The ordering
affects proof cost only. Acceptance requires a SAT proof on the primitive,
a fully consumed expression tree, and Formality against the unmodified map.
"""
from pathlib import Path
import sys

# Reject changes to the reference reduction rather than patching other logic.
TREE = """  always_comb begin
    for (int k = 0; k < 8; k++) l1[k] = term[2*k] + term[2*k+1];
    for (int k = 0; k < 4; k++) l2[k] = l1[2*k]   + l1[2*k+1];
    for (int k = 0; k < 2; k++) l3[k] = l2[2*k]   + l2[2*k+1];
    delta_o = l3[0] + l3[1];
  end
endmodule : groq_mxm_col_int8"""
CSA = """  function automatic [39:0] compress3(
      input [19:0] a, input [19:0] b, input [19:0] c);
    compress3 = {a ^ b ^ c, (((a & b) | ((a ^ b) & c)) << 1)};
  endfunction"""
HARNESS = """module csa_check(input [19:0] a, b, c, output mismatch);
%s
  wire [19:0] s, carry;
  assign {s, carry} = compress3(a, b, c);
  wire [19:0] direct = a + b + c;
  wire [19:0] reduced = s + carry;
  assign mismatch = (direct != reduced);
endmodule
""" % CSA
COLUMN = (
    (14, 15, 12), (13, 8, 9), (0, 1, 10), (11, 2, 3), (4, 5, 6),
    ('s0', 'c0', 's1'), ('c1', 's2', 'c2'), ('s3', 'c3', 's4'),
    ('s5', 'c5', 's6'), ('c6', 's7', 'c7'), ('s8', 'c8', 's9'),
    ('c9', 'c4', 7), ('s10', 'c10', 's11'), ('s12', 'c12', 'c11'),
)


# Both groupings are mathematically interchangeable. The standalone
# column and instantiated slice were lowered in different operand orders.
SLICE = (
    (10, 11, 8), (9, 6, 7), (4, 5, 2), (3, 14, 15), (12, 13, 0),
    *COLUMN[5:11], ('c9', 'c4', 1), *COLUMN[12:],
)


def normalize(src, groups):
    if (src.count(TREE) != 1 or
            any(line not in src for line in ("logic signed [19:0] l1     [0:7];",
                                             "logic signed [19:0] l2     [0:3];",
                                             "logic signed [19:0] l3     [0:1];")) or
            "logic signed [19:0] term   [0:15];" not in src or
            "output logic signed [19:0] delta_o" not in src):
        raise ValueError("Unrecognized reduction or width")
    # All operations are in Z/(2^20). The three pairwise levels and
    # final addition of TREE consume each term exactly once. Maintain
    # the same sum by replacing three live words with two at each step.
    live = {k: f"term[{k}]" for k in range(16)}
    code = [CSA]
    for index, triple in enumerate(groups):
        if len(triple) != 3:
            raise ValueError("Expected a 3:2 compressor")
        inputs = [live.pop(name) for name in triple]
        s, c = f"s{index}", f"c{index}"
        code.append(f"  wire [19:0] {s}, {c};")
        code.append(f"  assign {{{s}, {c}}} = compress3({', '.join(inputs)});")
        live[s], live[c] = s, c
    if set(live) != {"s13", "c13"}:
        raise ValueError("Incomplete reduction")
    code += ["  assign delta_o = s13 + c13;", "endmodule : groq_mxm_col_int8"]
    return src.replace(TREE, "\n".join(code))


if __name__ == "__main__":
    original = Path(sys.argv[1]).read_text()
    groups = {"groq_mxm_col_int8": COLUMN, "groq_mxm_slice": SLICE}[sys.argv[2]]
    normalized = normalize(original, groups)
    Path("csa_check.sv").write_text(HARNESS)
    Path("ref_mxm.sv").write_text(normalized)
    print("REDUCTION_CONSERVATION inputs=16 width=20 compressors=14 final_add=1")
