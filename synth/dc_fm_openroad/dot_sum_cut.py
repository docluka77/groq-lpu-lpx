"""Bind a free signed prefix to an actual DOT loop step and isolate its consumer."""
from hashlib import sha256
from pathlib import Path
import sys

TOP = "groq_mxfp8_nvfp4_dot_engine"
CLOCK = "  input  logic                       clk,"
SUM = "lane16_tree_sum_comb"
FINAL = "((&lane16_is_zero)    ? 32'sd0 : " + SUM + ")));"
FREE = "  input logic signed [31:0] lemma_sum_i, lemma_scaled_i,\n"
PORTS = """  input logic [3:0] lemma_k,
  input logic signed [31:0] lemma_prefix,
  input logic signed [24:0] lemma_term,
  output logic signed [31:0] lemma_next,
"""
REF = "a5b16679f75cb836fa6fa4a593533fa899a23257d51fc1b285c8e62f33b9de56"
IMPL = "3f9ddfe6fc8cd40bf6a15d53d1651c8d274df6a6ec283ad808748856cc0d98cb"


def once(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Expected exactly one occurrence of {before!r}")
    return text.replace(before, after)


def consumer(src):
    # Two common free operands at the final selector. The SAT probes
    # separately verify the signed lane sum and NVFP4 scale product.
    if "lemma_" in src:
        raise ValueError("Cut input collision")
    endpoint = FINAL.replace(SUM, "lemma_sum_i")
    cut = once(once(src, CLOCK, FREE + CLOCK), FINAL, endpoint)
    scaled = "32'sd0 : nvfp4_e4m3_scaled_comb) :"
    scaled_cut = scaled.replace("nvfp4_e4m3_scaled_comb", "lemma_scaled_i")
    cut = once(cut, scaled, scaled_cut)
    restored = once(once(once(cut, FREE, ""), endpoint, FINAL), scaled_cut, scaled)
    if restored != src:
        raise ValueError("Consumer transformation was not reversible")
    return cut


def step(src, name, ref):
    # Replace the incoming prefix and term just before one arbitrary
    # iteration. Keep the original assignment, cast and actual loop bound.
    acc = SUM if ref else "lane16_tree_sum"
    width = "32" if ref else "SUM_W"
    init = acc + (" = 32'sd0;" if ref else " = '0;")
    operand = "lane16_signed[i]" if ref else "SUM_W'(lane16_signed[i])"
    add = f"{acc} = {acc} + {operand};"
    start = "lemma_next = '0;\n    "
    preload = f"""if (i == {{28'd0, lemma_k}}) begin
        {acc} = {width}'(lemma_prefix);
        lane16_signed[i] = 32'(lemma_term);
      end
      """
    tap = f"\n      if (i == {{28'd0, lemma_k}}) lemma_next = 32'({acc});"
    temp = once(src, CLOCK, PORTS + CLOCK)
    temp = once(temp, init, start + init)
    temp = once(temp, add, preload + add + tap)
    undo = once(once(once(once(temp, PORTS, ""), start, ""), preload, ""), tap, "")
    if undo != src:
        raise ValueError("Step transformation was not reversible")
    return temp.replace(TOP, name).replace(TOP.upper(), name.upper())


def generate(folder):
    for side, name, digest in (("ref", "dot_step_ref", REF), ("impl", "dot_step_impl", IMPL)):
        path = folder / side / "rtl" / (TOP + ".sv")
        src = path.read_bytes()
        if sha256(src).hexdigest() != digest:
            raise ValueError(f"Unreviewed {side} RTL")
        (folder / (side + ".original.sv")).write_bytes(src)
        (folder / (name + ".sv")).write_text(step(src.decode(), name, side == "ref"))
        path.write_text(consumer(src.decode()))


if __name__ == "__main__":
    generate(Path(sys.argv[1]))
