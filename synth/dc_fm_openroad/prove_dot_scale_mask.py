"""Compare the full 16-lane DOT combinational stage before and after late scale masking.

Separate data and predicate cases so equivalent arithmetic merges structurally.
The two non-identical predicate combinations are confined to mode 5. The
predicate lemma checks this on the real expressions. No input constraints
apply to the operands, scales, or skip enable in the four data proofs.
"""
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import sys

REF = "4e48a85b8a7c4d1b6f6b69b4e6a955a77078dd767da2aeeef71999054737173b"
DUT = "f6d7d60250bbafff857f87a31f54f2239d0edc10bba08d2e04e7667524fbd4bd"
BEGIN = "  localparam logic [2:0] MODE_INT8_SYM"
END = "  // 4. Pipeline Stage 1 Registers"
PORTS = """input logic [2:0] mode, input logic zero_skip_en_i,
 input logic [7:0] act_scale_e8m0_i, wt_scale_e8m0_i,
 input logic [127:0] act_stream_i, wt_stream_i"""
CALL = "mode,zero_skip_en_i,act_scale_e8m0_i,wt_scale_e8m0_i,act_stream_i,wt_stream_i"


def read(path, digest):
    data = Path(path).read_bytes()
    if sha256(data).hexdigest() != digest:
        raise ValueError("unreviewed input " + str(path))
    return data.decode()


def predicate(text, signal):
    key = "  assign " + signal + " = "
    if text.count(key) != 1:
        raise ValueError("ambiguous predicate " + signal)
    return key + text.split(key)[1].split(";")[0] + ";"


def stage(src, name, regular, block):
    mode = "mode" if regular == block else "3'd5"
    body = src[src.index(BEGIN):src.index(END)]
    for sig, val in (("regular_block_zero", regular), ("block_zero_skip_comb", block)):
        body = body.replace(predicate(body, sig), f"  assign {sig} = 1'b{val};")
    return f"""module {name}({PORTS}, output logic [39:0] d);
  localparam int P_LANES = 16;
  wire [2:0] mode_i = {mode};
{body}
  assign d = {{tree_sum_comb, zero_skip_lanes_comb, block_zero_skip_comb, nan_inf_comb}};
endmodule
"""


def prove(folder, key, text, mutant=False):
    (folder / (key + ".sv")).write_text(text)
    action = "-falsify" if mutant else "-verify"
    script = f"""read_slang --single-unit --top compare {key}.sv
prep -top compare -flatten
memory_map
opt -full
check -assert
sat {action} -timeout 60 -prove bad 0 -show-inputs
"""
    (folder / (key + ".ys")).write_text(script)
    log = folder / (key + ".log")
    with log.open("x") as fp:
        subprocess.run(["yosys", "-m", "slang", "-s", key + ".ys"], cwd=folder,
                       stdout=fp, stderr=subprocess.STDOUT, check=True)
    expected = "model found: FAIL!" if mutant else "no model found: SUCCESS!"
    if log.read_text().count("SAT proof finished - " + expected) != 1:
        raise ValueError("unexpected SAT result for " + key)


def main(ref_path, dut_path, out):
    ref, dut = read(ref_path, REF), read(dut_path, DUT)
    if ref[:ref.index(BEGIN)] != dut[:dut.index(BEGIN)] or ref[ref.index(END):] != dut[dut.index(END):]:
        raise ValueError("pipeline or interface drift")
    b, r = (predicate(ref, s) for s in ("block_zero_skip_comb", "regular_block_zero"))
    if b not in dut or r not in dut:
        raise ValueError("predicate drift")
    folder = Path(out).resolve()
    folder.mkdir()
    prove(folder, "predicate", f"""module compare({PORTS}, output logic bad);
  localparam logic [2:0] MODE_NVFP4_E4M3_SCALE = 3'd5;
  wire [2:0] mode_i = mode;
  wire regular_block_zero, block_zero_skip_comb;
{r}
{b}
  assign bad = (mode != 5) && (regular_block_zero != block_zero_skip_comb);
endmodule
""")
    miter = f"""module compare({PORTS}, output logic bad);
  wire [39:0] left, right;
  original a({CALL},left);
  candidate b({CALL},right);
  assign bad = (left != right);
endmodule
"""
    for r, b in ((0, 0), (1, 1), (0, 1), (1, 0)):
        a = stage(ref, "original", r, b)
        c = stage(dut, "candidate", r, b)
        prove(folder, f"data_{r}{b}", a + c + miter)
        if r == b == 1:
            # Make one skipped lane invisible to the telemetry counter.
            token = "lane16_is_zero[i] = regular_block_zero || lane16_is_zero[i];"
            if c.count(token) != 1:
                raise ValueError("mutation site drift")
            mutation = c.replace(token, "lane16_is_zero[i] = (i != 0) || lane16_is_zero[i];")
            prove(folder, "count_fault", a + mutation + miter, True)
    hashes = {p.name: sha256(p.read_bytes()).hexdigest() for p in sorted(folder.iterdir())}
    print(json.dumps(dict(reference=REF, candidate=DUT, width=40, lanes=16,
                          predicates=1, cases=4, mutants=1, sha256=hashes), indent=2))


if __name__ == "__main__":
    main(*sys.argv[1:])
