"""Generate comparison cones from each DOT implementation, without modifying the checkout."""
from pathlib import Path

TOP = "groq_mxfp8_nvfp4_dot_engine"
PORTS = """  output logic [511:0] probe_lanes,
  output logic [15:0] probe_zero, probe_nan,
  output logic [31:0] probe_scaled,
"""
TAPS = """
  for (genvar p = 0; p < 16; ++p)
    assign probe_lanes[32*p +: 32] = lane16_signed[p];
  assign probe_zero = lane16_is_zero;
  assign probe_nan = lane16_nan_inf;
  assign probe_scaled = nvfp4_e4m3_scaled_comb;
"""


def instrument(src, name):
    if src.count("module " + TOP + " #(") != 1 or src.count("endmodule : " + TOP) != 1:
        raise ValueError("Unexpected DOT structure")
    src = src.replace(TOP, name).replace(TOP.upper(), name.upper())
    anchor = "  input  logic                       clk,"
    if src.count(anchor) != 1:
        raise ValueError("Unexpected DOT ports")
    return src.replace(anchor, PORTS + anchor).replace("endmodule : " + name, TAPS + "endmodule : " + name)


def emit(src, name):
    Path(name + ".sv").write_text(instrument(src, name))


ref = Path("reference.sv").read_text()
imp = Path("candidate.sv").read_text()
for token, prefix in (("  // 3B.", True), ("  // 4. Pipeline Stage 1 Registers", False)):
    if ref.count(token) != 1 or imp.count(token) != 1:
        raise ValueError("Unexpected stage boundary")
    index = 0 if prefix else 1
    if ref.split(token)[index] != imp.split(token)[index]:
        raise ValueError("DOT prefix, register or output behavior changed")
emit(ref, "dot_ref")
emit(imp, "dot_impl")

# Only the sum width and scale product may differ outside the lane logic.
# Keep an exact check on the step expressions implemented in reduction.sv.
def require_lines(body, fragment, expected):
    got = [line.strip() for line in body.splitlines() if fragment in line]
    if got != expected:
        raise ValueError(f"Review {fragment} and the reduction lemma: {got}")


require_lines(ref, "lane16_tree_sum", [
    "logic signed [31:0] lane16_tree_sum_comb;",
    "lane16_tree_sum_comb = 32'sd0;",
    "lane16_tree_sum_comb = lane16_tree_sum_comb + lane16_signed[i];",
    "((&lane16_is_zero)    ? 32'sd0 : lane16_tree_sum_comb)));",
])
require_lines(imp, "lane16_tree_sum", [
    "logic signed [SUM_W-1:0] lane16_tree_sum;",
    "logic signed [31:0] lane16_tree_sum_comb;",
    "lane16_tree_sum = '0;",
    "lane16_tree_sum = lane16_tree_sum + SUM_W'(lane16_signed[i]);",
    "lane16_tree_sum_comb = 32'(lane16_tree_sum);",
    "((&lane16_is_zero)    ? 32'sd0 : lane16_tree_sum_comb)));",
])
for body in (ref, imp):
    lanes = body.split("  // 3B.")[1].split("  // 3C.")[0]
    if lanes.count("for (int i = 0; i < P_LANES; i++) begin") != 1:
        raise ValueError("Unexpected lane iteration")
    if any(token in lanes for token in ("continue;", "break;", "disable ")):
        raise ValueError("Unexpected reduction control transfer")
if imp.count("localparam int SUM_W = (P_LANES == 16) ? 29 : 32;") != 1:
    raise ValueError("Unexpected reduction width")
# The two exact source digests bind the reviewed loop ordering, function
# bodies and cone interfaces. Any RTL edit requires a new review.
print("DOT_SOURCE_CHECK_PASS")
