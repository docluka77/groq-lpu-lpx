"""Guard a slang 0.53+81 init attribute on the native combinational index."""
from pathlib import Path
import re
import sys


def normalize(source, result, rtl):
    original = source.read_text()
    # Only this local 'int c' in the combinational 16-lane loop qualifies.
    code = rtl.read_text().splitlines()
    if [s.strip() for s in code[170:176]] != [
        "always_comb begin", "for(int j=0;j<16;j++) begin", "int c;",
        "wide bin_id;", "bin_id=0;", "c=16*idx+j;"
    ]:
        raise ValueError("check the index assignment in the current RTL")
    attr = "  attribute \\init 0\n"
    decl = '  attribute \\src "rtl/groq_native_cluster.sv:173.17"\n  wire width 32 $175.$2.c\n'
    if original.count(attr+decl) != 1:
        raise ValueError("expected exactly one known index initializer")
    where = original.index(attr+decl)
    if original[original.rindex("\nmodule ",0,where):].splitlines()[1] != "module \\groq_native_cluster":
        raise ValueError("index outside top")
    # A combinational adder drives the complete wire. No flop or memory
    # initializer can pass this check. The input census checks driver conflicts.
    driver = r"^  cell \$add \S+\n(?:    parameter [^\n]+\n)+    connect \\A \S+\n    connect \\B 15\n    connect \\Y \$175\.\$2\.c\n  end$"
    if len(re.findall(driver, original, re.M)) != 1:
        raise ValueError("expected a single combinational index driver")
    with result.open('x') as f:
        f.write(original[:where]+original[where+len(attr):])
    if result.read_text().replace(decl, attr+decl, 1) != original:
        raise ValueError("unexpected RTLIL change")
    print("NATIVE_INDEX_NORMALIZED one combinational init attribute")


if __name__ == "__main__":
    normalize(*map(Path,sys.argv[1:]))
